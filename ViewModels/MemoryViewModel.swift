import Foundation
import SwiftData
import Observation

/// 长期记忆管理：候选检测、去重、注入组装（≤300 token）、增删改查、全局开关。
/// 模型不能自行增删改记忆——所有写操作都由用户 UI 确认后调用本类方法。
@MainActor
@Observable
final class MemoryViewModel {
    var errorMessage: String?
    var lastInjectionInfo: String = ""

    private let mctx: ModelContext
    private let bridge: LlamaBridge
    private let settings: SettingsStore

    private let memoryTokenLimit = 300
    private let maxMemoriesPerTurn = 5
    private let globalEnabledKey = "memory_global_enabled"
    private let debugPromptKey = "memory_debug_save_prompt"

    init(mctx: ModelContext, bridge: LlamaBridge, settings: SettingsStore) {
        self.mctx = mctx; self.bridge = bridge; self.settings = settings
    }

    var globalEnabled: Bool {
        get { UserDefaults.standard.object(forKey: globalEnabledKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: globalEnabledKey)
            MemoryLogger.log("全局开关=\(newValue)")
        }
    }

    var debugSavePrompt: Bool {
        get { UserDefaults.standard.object(forKey: debugPromptKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: debugPromptKey) }
    }

    // MARK: - 候选检测（固定规则）

    /// 识别"记住/记一下/remember"，提取完整事实。不自动保存、不注入本轮。
    struct Candidate { let content: String; let type: String }

    func detectCandidate(in text: String) -> Candidate? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        let triggers = ["记住", "记一下", "记着", "请记得", "remember"]
        guard triggers.contains(where: { lower.contains($0) }) else { return nil }
        // 提取触发词之后的完整内容，清洗
        var content = t
        for trig in triggers {
            if let range = lower.range(of: trig) {
                content = String(t[range.upperBound...])
                break
            }
        }
        content = content.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,。.：: ")))
        guard !content.isEmpty else { return nil }
        MemoryLogger.log("候选检测：'\(content)' from '\(t)'")
        return Candidate(content: content, type: "fact")
    }

    /// 查重复（内容完全相同视为重复）。
    func isDuplicate(_ content: String) -> Bool {
        let descriptor = FetchDescriptor<MemoryItem>(predicate: #Predicate { $0.content == content })
        let existing = (try? mctx.fetch(descriptor)) ?? []
        return !existing.isEmpty
    }

    // MARK: - 写入（仅用户确认后调用）

    func saveMemory(content: String, type: String = "fact",
                    conversationID: UUID?, messageID: UUID?) {
        let cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let now = Date()
        let item = MemoryItem(content: cleaned, createdAt: now, updatedAt: now,
                              isEnabled: true, sourceConversationID: conversationID,
                              sourceMessageID: messageID, memoryType: type)
        mctx.insert(item)
        try? mctx.save()
        MemoryLogger.log("保存记忆 id=\(item.id.uuidString) content='\(cleaned)' scope=\(conversationID?.uuidString ?? "global")")
    }

    func updateMemory(_ item: MemoryItem, content: String) {
        item.content = content
        item.updatedAt = Date()
        try? mctx.save()
        MemoryLogger.log("编辑记忆 id=\(item.id.uuidString) content='\(content)'")
    }

    func deleteMemory(_ item: MemoryItem) {
        MemoryLogger.log("删除记忆 id=\(item.id.uuidString) content='\(item.content)'")
        mctx.delete(item); try? mctx.save()
    }

    func clearAll() {
        let all = (try? mctx.fetch(FetchDescriptor<MemoryItem>())) ?? []
        for item in all { mctx.delete(item) }
        try? mctx.save()
        MemoryLogger.log("清空全部记忆，条数=\(all.count)")
    }

    /// 删除会话时：明确删除该会话的会话记忆（全局记忆保留）。
    func deleteMemories(forConversationID cid: UUID) {
        let all = (try? mctx.fetch(FetchDescriptor<MemoryItem>())) ?? []
        var n = 0
        for item in all where item.sourceConversationID == cid { mctx.delete(item); n += 1 }
        try? mctx.save()
        MemoryLogger.log("删除会话记忆 cid=\(cid.uuidString) 条数=\(n)（全局记忆保留）")
    }

    // MARK: - 注入组装

    /// 读取全局 + 当前会话的启用记忆，按 updatedAt 倒序，最多5条，总计≤300 token。
    func buildInjection(conversationID: UUID) -> (block: String, count: Int, tokens: Int) {
        guard globalEnabled else {
            lastInjectionInfo = "全局关闭，未注入"
            return ("", 0, 0)
        }
        let all = (try? mctx.fetch(FetchDescriptor<MemoryItem>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]))) ?? []
        let eligible = all.filter { $0.isEnabled && ($0.sourceConversationID == nil || $0.sourceConversationID == conversationID) }

        var selected: [MemoryItem] = []
        var totalTokens = 0
        var skipped: [String] = []
        for m in eligible {
            if selected.count >= maxMemoriesPerTurn { skipped.append("\(m.id.uuidString):超过每轮上限"); continue }
            let tokens = tokenCount(m.content)
            if totalTokens + tokens > memoryTokenLimit { skipped.append("\(m.id.uuidString):超300token上限(\(tokens))"); continue }
            selected.append(m); totalTokens += tokens
        }
        let block = selected.map { "- \($0.content)" }.joined(separator: "\n")
        lastInjectionInfo = "注入 \(selected.count) 条 / \(totalTokens) token；跳过 \(skipped.joined(separator: "; "))"
        MemoryLogger.log("注入 cid=\(conversationID.uuidString) 条数=\(selected.count) tokens=\(totalTokens) 跳过=\(skipped)")
        return (block, selected.count, totalTokens)
    }

    /// token 统计：用当前 tokenizer；未加载时按中英混合估算。
    func tokenCount(_ text: String) -> Int {
        let n = bridge.tokenCount(forText: text)
        if n >= 0 { return Int(n) }
        // 回退估算：中文约1字/token，英文约4字符/token
        var chinese = 0, other = 0
        for ch in text { if ch.unicodeScalars.first?.value ?? 0 > 0x4E00 { chinese += 1 } else { other += 1 } }
        return chinese + other / 4 + 1
    }
}
