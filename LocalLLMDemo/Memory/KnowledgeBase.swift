import Combine
import Foundation

// MARK: - 片段

struct KnowledgeChunk: Identifiable, Codable, Equatable {
    var id = UUID()
    var text: String
    var title: String
    var url: String
    var fetchedAt = Date()
}

// MARK: - 知识库

/// 网页正文切块后存本地，检索用字符二元组 + BM25。
/// 不用 embedding：0.5B 的向量质量差，而且多一份模型就多一份内存。
@MainActor
final class KnowledgeBase: ObservableObject {
    @Published private(set) var chunks: [KnowledgeChunk] = []

    static let maxChunks = 400
    private static let chunkSize = 200
    private static let chunkOverlap = 40

    private let fileURL: URL

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        fileURL = documents.appendingPathComponent("knowledge.json")
        load()
    }

    var sourceCount: Int { Set(chunks.map { $0.url }).count }
    var isEmpty: Bool { chunks.isEmpty }

    // MARK: 写入

    /// 同一 URL 重新抓取时替换旧内容。返回新增的片段数。
    @discardableResult
    func addPage(_ page: WebPage) -> Int {
        chunks.removeAll { $0.url == page.url }
        let pieces = Self.split(page.text)
        guard !pieces.isEmpty else { return 0 }

        let existing = Set(chunks.map { $0.text })
        let fresh = pieces
            .filter { !existing.contains($0) }
            .map { KnowledgeChunk(text: $0, title: page.title, url: page.url) }
        guard !fresh.isEmpty else { return 0 }

        chunks.insert(contentsOf: fresh, at: 0)
        prune()
        save()
        return fresh.count
    }

    func removeSource(_ url: String) {
        chunks.removeAll { $0.url == url }
        save()
    }

    func clear() {
        chunks.removeAll()
        save()
    }

    private func prune() {
        guard chunks.count > Self.maxChunks else { return }
        chunks.sort { $0.fetchedAt > $1.fetchedAt }
        chunks.removeLast(chunks.count - Self.maxChunks)
    }

    // MARK: 检索

    func search(_ query: String, limit: Int = 3) -> [KnowledgeChunk] {
        guard !chunks.isEmpty else { return [] }
        let queryTokens = Set(Self.tokens(query))
        guard !queryTokens.isEmpty else { return [] }

        let docs = chunks.map { Self.tokens($0.text) }
        let averageLength = Double(docs.reduce(0) { $0 + $1.count }) / Double(max(1, docs.count))
        let k1 = 1.4, b = 0.75

        var documentFrequency: [String: Int] = [:]
        for doc in docs {
            for token in Set(doc) { documentFrequency[token, default: 0] += 1 }
        }

        let total = Double(docs.count)
        var scored: [(index: Int, score: Double)] = []

        for (index, doc) in docs.enumerated() {
            var termFrequency: [String: Int] = [:]
            for token in doc { termFrequency[token, default: 0] += 1 }

            var score = 0.0
            for token in queryTokens {
                guard let frequency = termFrequency[token] else { continue }
                let df = Double(documentFrequency[token] ?? 0)
                let idf = log(1 + (total - df + 0.5) / (df + 0.5))
                let length = Double(doc.count)
                let denominator = Double(frequency) + k1 * (1 - b + b * length / max(1, averageLength))
                score += idf * Double(frequency) * (k1 + 1) / denominator
            }
            if score > 0 { scored.append((index, score)) }
        }

        scored.sort { $0.score > $1.score }

        var picked: [KnowledgeChunk] = []
        var perSource: [String: Int] = [:]
        for item in scored {
            let chunk = chunks[item.index]
            guard (perSource[chunk.url] ?? 0) < 2 else { continue }
            perSource[chunk.url, default: 0] += 1
            picked.append(chunk)
            if picked.count >= limit { break }
        }
        return picked
    }

    /// 把检索结果拼成 prompt 片段；总字数受控，避免挤爆 2048 上下文。
    static func contextBlock(from chunks: [KnowledgeChunk], maxCharacters: Int = 640) -> String {
        guard !chunks.isEmpty else { return "" }
        var lines: [String] = []
        var total = 0
        lines.append("【本地知识库摘录】以下是之前抓取并保存的网页内容，按与问题的相关度排序：")
        for (index, chunk) in chunks.enumerated() {
            guard total + chunk.text.count <= maxCharacters else { break }
            total += chunk.text.count
            lines.append("\(index + 1).（来源：\(chunk.title)）\(chunk.text)")
        }
        guard lines.count > 1 else { return "" }
        lines.append("只依据以上资料和你的常识回答；资料里没有就直说不知道，不要编造。")
        return lines.joined(separator: "\n")
    }

    // MARK: 切块

    static func split(_ text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        let separators = CharacterSet(charactersIn: "。！？；!?\n")
            .union(CharacterSet(charactersIn: ". "))
        let sentences = normalized.components(separatedBy: separators)
        var results: [String] = []
        var buffer = ""

        for sentence in sentences {
            let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if buffer.count + trimmed.count <= chunkSize {
                buffer += trimmed
            } else {
                if buffer.count >= 60 { results.append(buffer) }
                // 保留尾部一点内容做重叠，避免切在句子中间丢语义
                let tail = String(buffer.suffix(chunkOverlap))
                buffer = tail + trimmed
                if buffer.count > chunkSize * 2 { buffer = String(buffer.suffix(chunkSize)) }
            }
        }
        if buffer.count >= 60 { results.append(buffer) }
        return results
    }

    // MARK: 分词

    static func tokens(_ text: String) -> [String] {
        let lowered = Array(text.lowercased())
        var result: [String] = []
        var cjkRun: [Character] = []
        var latinRun = ""

        func flushCJK() {
            if cjkRun.count == 1 { result.append(String(cjkRun[0])) }
            if cjkRun.count >= 2 {
                for index in 0..<(cjkRun.count - 1) {
                    result.append(String(cjkRun[index...index + 1]))
                }
            }
            cjkRun.removeAll(keepingCapacity: true)
        }
        func flushLatin() {
            if latinRun.count >= 2 { result.append(latinRun) }
            latinRun = ""
        }

        for character in lowered {
            if character.isCJK {
                flushLatin()
                cjkRun.append(character)
            } else if character.isLetter || character.isNumber {
                flushCJK()
                latinRun.append(character)
            } else {
                flushCJK()
                flushLatin()
            }
        }
        flushCJK()
        flushLatin()
        return result
    }

    // MARK: 落盘

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([KnowledgeChunk].self, from: data) else { return }
        chunks = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(chunks) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

extension Character {
    var isCJK: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3040...0x30FF, 0xAC00...0xD7AF, 0xF900...0xFAFF:
            return true
        default:
            return false
        }
    }
}
