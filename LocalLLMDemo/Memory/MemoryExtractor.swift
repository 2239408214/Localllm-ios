import Foundation

/// 每轮回答结束后，用同一个模型从最近对话里抽「关于用户的事实」。
/// 只跑几十个 token，失败就当没抽到，绝不影响对话本身。
@MainActor
final class MemoryExtractor {
    private let engine: LlamaEngine

    init(engine: LlamaEngine) {
        self.engine = engine
    }

    private static let systemPrompt = """
    你是一个信息抽取器，只负责从对话里挑出值得长期记住的用户信息。只输出条目，不解释。
    """

    func extract(recentTurns: [ChatTurn], existing: [String]) async -> [String] {
        guard engine.isModelLoaded else { return [] }

        let userText = recentTurns.last(where: { $0.role == "user" })?.content ?? ""
        guard userText.count >= 1 else { return [] }

        let prompt = Self.buildPrompt(turns: recentTurns, existing: existing)
        var output = ""
        do {
            for try await piece in engine.streamChat(
                messages: [.system(Self.systemPrompt), .user(prompt)],
                maxTokens: 96,
                sampling: SamplingConfig(
                    temperature: 0.2, topK: 20, topP: 0.9,
                    repeatPenalty: 1.05, repeatLastN: 32, seed: 42
                )
            ) {
                output += piece
                if output.count > 400 { break }
            }
        } catch {
            return []
        }

        // 只保留和用户这句话有交集的结果，压住小模型的凭空编造
        return Self.parse(output).filter { MemoryStore.similarity($0, userText) > 0.01 }
    }

    private static func buildPrompt(turns: [ChatTurn], existing: [String]) -> String {
        var lines: [String] = []
        lines.append("从下面的对话里，找出关于「用户本人」且以后还有用的信息：身份、职业、正在做的事、偏好、习惯、怎么称呼他。")
        lines.append("规则：")
        lines.append("- 一行一条，以「- 」开头，每条不超过 15 个字")
        lines.append("- 只写事实，不写对话；助手说的话不算用户信息")
        lines.append("- 已经在「已有」里的不要重复")
        lines.append("- 没有任何值得记的信息，就只输出：无")
        lines.append("")

        let known = existing.prefix(10)
        if !known.isEmpty {
            lines.append("已有：")
            for item in known { lines.append("- \(item)") }
            lines.append("")
        }

        lines.append("对话：")
        for turn in turns.filter({ $0.role != "system" }).suffix(6) {
            let speaker = turn.role == "assistant" ? "助手" : "用户"
            let content = String(turn.content.prefix(300))
            lines.append("\(speaker)：\(content)")
        }
        lines.append("")
        lines.append("提取：")
        return lines.joined(separator: "\n")
    }

    private static func parse(_ output: String) -> [String] {
        var results: [String] = []
        for rawLine in output.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            var line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            while let first = line.first, "-—•*·".contains(first) || first == " " {
                line.removeFirst()
            }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("提取") || line.hasPrefix("用户：") || line.hasPrefix("助手：") { continue }
            if line.contains("无") || line.contains("没有") { continue }
            if line.count < 4 || line.count > 40 { continue }
            if results.contains(line) { continue }
            results.append(line)
        }
        return results
    }
}
