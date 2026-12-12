import Combine
import Foundation

// MARK: - 记忆条目

struct MemoryItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var text: String
    var createdAt = Date()
    var enabled = true
    /// 钉住的条目每轮都会注入，不参与相关性筛选
    var pinned = false
    /// 自动抽取进来的（true）还是用户手动加的（false）
    var autoExtracted = true
}

// MARK: - 记忆库

/// 长期记忆：自动从对话里抽取「关于用户的事实」，回答前按相关度自动捞出来拼进 prompt。
/// 不改模型权重，删掉就回到初始行为。
@MainActor
final class MemoryStore: ObservableObject {
    @Published private(set) var items: [MemoryItem] = []

    /// 自动记忆总开关（写在 UserDefaults）
    @Published var autoExtractEnabled: Bool {
        didSet { UserDefaults.standard.set(autoExtractEnabled, forKey: Self.autoKey) }
    }

    static let autoKey = "memoryAutoExtractEnabled"

    private static let maxInjectedItems = 5
    private static let maxInjectedCharacters = 420
    private static let maxPinnedInjected = 2
    private static let maxItems = 80
    private static let maxCharactersPerItem = 80

    private let fileURL: URL

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        fileURL = documents.appendingPathComponent("memories.json")
        if UserDefaults.standard.object(forKey: Self.autoKey) == nil {
            UserDefaults.standard.set(true, forKey: Self.autoKey)
        }
        autoExtractEnabled = UserDefaults.standard.bool(forKey: Self.autoKey)
        load()
    }

    var enabledCount: Int { items.filter { $0.enabled }.count }

    // MARK: 检索

    /// 根据这一轮用户说的话，挑出相关记忆。没有相关的就只给钉住的。
    func relevant(to query: String, limit: Int = MemoryStore.maxInjectedItems) -> [MemoryItem] {
        let candidates = items.filter { $0.enabled }
        guard !candidates.isEmpty else { return [] }

        var scored: [(MemoryItem, Double)] = []
        for item in candidates {
            var score = Self.similarity(query, item.text)
            if item.pinned { score += 0.35 }
            scored.append((item, score))
        }
        scored.sort { $0.1 > $1.1 }

        var picked: [MemoryItem] = []
        var pinnedCount = 0
        for (item, score) in scored {
            if item.pinned {
                guard pinnedCount < Self.maxPinnedInjected else { continue }
                pinnedCount += 1
            } else {
                // 太不相关的就不注入，避免小模型被无关信息带偏
                guard score >= 0.08 else { continue }
            }
            picked.append(item)
            if picked.count >= limit { break }
        }
        return picked
    }

    /// 为这一轮生成拼 system prompt。
    func promptFragment(for query: String) -> String {
        let picked = relevant(to: query)
        guard !picked.isEmpty else { return "" }

        var lines: [String] = []
        var total = 0
        for item in picked {
            guard total + item.text.count <= Self.maxInjectedCharacters else { break }
            total += item.text.count
            lines.append("- \(item.text)")
        }
        guard !lines.isEmpty else { return "" }
        return "\n\n你可能记得以下几点（和当前问题相关就用上，无关就忽略，不要复述）：\n" + lines.joined(separator: "\n")
    }

    // MARK: 写入

    /// 自动抽取的结果入口：去重、去废话、限长。
    @discardableResult
    func addExtracted(_ raw: String) -> Bool {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "-—•*· \t1234567890.、）)"))
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 4, text.count <= 60 else { return false }
        guard !text.contains("无"), !text.contains("没有提取") else { return false }
        return insert(text, auto: true)
    }

    /// 用户手动加
    @discardableResult
    func addManual(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        return insert(String(text.prefix(Self.maxCharactersPerItem)), auto: false)
    }

    private func insert(_ text: String, auto: Bool) -> Bool {
        // 相似的就不重复存
        if items.contains(where: { Self.similarity($0.text, text) >= 0.55 || $0.text == text }) {
            return false
        }
        items.insert(MemoryItem(text: text, autoExtracted: auto), at: 0)
        if items.count > Self.maxItems {
            // 先淘汰最旧的未钉住条目
            if let idx = items.lastIndex(where: { !$0.pinned }) {
                items.remove(at: idx)
            } else {
                items.removeLast()
            }
        }
        save()
        return true
    }

    func remove(_ item: MemoryItem) {
        items.removeAll { $0.id == item.id }
        save()
    }

    func setEnabled(_ item: MemoryItem, _ enabled: Bool) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].enabled = enabled
        save()
    }

    func setPinned(_ item: MemoryItem, _ pinned: Bool) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].pinned = pinned
        save()
    }

    func removeAll() {
        items.removeAll()
        save()
    }

    // MARK: 相似度

    /// 字符二元组 Dice 系数。中文不需要分词，几十条记忆足够用。
    static func similarity(_ a: String, _ b: String) -> Double {
        let sa = bigrams(a)
        let sb = bigrams(b)
        guard !sa.isEmpty, !sb.isEmpty else { return 0 }
        let overlap = sa.intersection(sb).count
        return 2.0 * Double(overlap) / Double(sa.count + sb.count)
    }

    private static func bigrams(_ text: String) -> Set<String> {
        let cleaned = text.lowercased().filter { $0.isLetter || $0.isNumber }
        let chars = Array(cleaned)
        guard chars.count >= 2 else { return Set(chars.map(String.init)) }
        var result = Set<String>()
        for i in 0..<(chars.count - 1) {
            result.insert(String(chars[i...i + 1]))
        }
        return result
    }

    // MARK: 落盘

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([MemoryItem].self, from: data) else { return }
        items = decoded
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
