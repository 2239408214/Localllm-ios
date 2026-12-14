import Foundation
import SwiftData
import Observation
import CommonCrypto

/// 长期记忆（自动记忆版）：检测到值得记的信息自动保存，不弹窗。
/// 记忆以完整事实保存（如"用户让助手记住数字 8888"），注入时按相关性+时间筛选，≤5条≤300token。
/// 模型输出永远不触发记忆写入——只有用户消息里的表达才产生候选。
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
        set { UserDefaults.standard.set(newValue, forKey: globalEnabledKey); MemoryLogger.log("全局开关=\(newValue)") }
    }
    var debugSavePrompt: Bool {
        get { UserDefaults.standard.object(forKey: debugPromptKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: debugPromptKey) }
    }

    // MARK: - 候选检测（完整事实）

    struct Candidate { let content: String; let summary: String; let type: String }

    /// 从用户消息检测候选记忆，返回完整事实。不写库、不弹窗。
    /// 规则：1) 明确的"记住X"；2) 偏好/计划/重要事实的轻量模式。不保存所有对话。
    func detectCandidate(in text: String) -> Candidate? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let lower = t.lowercased()

        // 规则1：明确的记忆指令
        let triggers = ["记住", "记一下", "记着", "请记得", "别忘了", "remember"]
        if let trig = triggers.first(where: { lower.contains($0) }),
           let range = lower.range(of: trig) {
            var fact = String(t[range.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,。.：: ")))
            if !fact.isEmpty {
                // 完整事实，不是裸内容
                let content = "用户让助手记住：\(fact)。"
                let summary = String(fact.prefix(24))
                MemoryLogger.log("候选(明确)：'\(content)' from '\(t)'")
                return Candidate(content: content, summary: summary, type: "fact")
            }
        }

        // 规则2：个人偏好（轻量，不保存所有对话）
        let prefPatterns = ["我喜欢", "我偏好", "我讨厌", "我不喜欢", "我喜欢用", "请简洁", "请简短"]
        if let pat = prefPatterns.first(where: { t.contains($0) }) {
            let content = "\(t)。"
            MemoryLogger.log("候选(偏好)：'\(content)'")
            return Candidate(content: content, summary: String(t.prefix(24)), type: "preference")
        }

        // 规则3：计划 / 重要事实
        let planPatterns = ["我计划", "我打算", "明天我要", "下周我要", "我的名字是", "我叫", "我是"]
        if let pat = planPatterns.first(where: { t.contains($0) }), t.count <= 60 {
            let content = "\(t)。"
            MemoryLogger.log("候选(计划/事实)：'\(content)'")
            return Candidate(content: content, summary: String(t.prefix(24)), type: "plan")
        }
        return nil
    }

    /// 自动保存候选（用户确认已由"自动记忆"策略代替：不再弹窗）。
    /// 相同内容不重复；语义相关（关键词重合高）则更新原记忆的 updatedAt 和内容。
    @discardableResult
    func autoSave(_ cand: Candidate, conversationID: UUID?, messageID: UUID?) -> String {
        let all = (try? mctx.fetch(FetchDescriptor<MemoryItem>())) ?? []
        // 完全相同：不重复
        if let exact = all.first(where: { $0.content == cand.content }) {
            exact.updatedAt = Date(); try? mctx.save()
            MemoryLogger.log("重复跳过（内容相同）id=\(exact.id.uuidString)")
            return "duplicate"
        }
        // 高重合：更新已有记忆
        if let related = all.first(where: { similarity($0.content, cand.content) >= 0.6 }) {
            related.content = cand.content
            related.summary = cand.summary
            related.updatedAt = Date()
            related.memoryType = cand.type
            try? mctx.save()
            MemoryLogger.log("相关内容更新 id=\(related.id.uuidString) content='\(cand.content)' updatedAt=\(related.updatedAt)")
            return "updated"
        }
        let now = Date()
        let item = MemoryItem(content: cand.content, summary: cand.summary,
                              createdAt: now, updatedAt: now, isEnabled: true,
                              sourceConversationID: conversationID, sourceMessageID: messageID,
                              memoryType: cand.type)
        mctx.insert(item); try? mctx.save()
        MemoryLogger.log("自动保存 id=\(item.id.uuidString) content='\(cand.content)' type=\(cand.type) scope=\(conversationID?.uuidString ?? "global")")
        return "saved"
    }

    /// 关键词重合度（0~1），用于相关性与重复判断。后续可换本地向量。
    private func similarity(_ a: String, _ b: String) -> Double {
        let wa = Set(tokens(a)), wb = Set(tokens(b))
        guard !wa.isEmpty, !wb.isEmpty else { return 0 }
        return Double(wa.intersection(wb).count) / Double(wa.union(wb).count)
    }
    private func tokens(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        for ch in s {
            if ch.isLetter || ch.isNumber { cur.append(ch) }
            else { if !cur.isEmpty { out.append(cur.lowercased()); cur = "" } }
        }
        if !cur.isEmpty { out.append(cur.lowercased()) }
        // 中文按字
        for ch in s where ch.unicodeScalars.first?.value ?? 0 > 0x4E00 { out.append(String(ch)) }
        return out
    }

    // MARK: - 写操作（用户 UI 触发，模型无权限）

    func updateMemory(_ item: MemoryItem, content: String) {
        item.content = content; item.summary = String(content.prefix(24)); item.updatedAt = Date()
        try? mctx.save(); MemoryLogger.log("编辑记忆 id=\(item.id.uuidString) content='\(content)'")
    }
    func deleteMemory(_ item: MemoryItem) {
        MemoryLogger.log("删除记忆 id=\(item.id.uuidString) content='\(item.content)'")
        mctx.delete(item); try? mctx.save()
    }
    func clearAll() {
        let all = (try? mctx.fetch(FetchDescriptor<MemoryItem>())) ?? []
        for item in all { mctx.delete(item) }
        try? mctx.save(); MemoryLogger.log("清空全部记忆，条数=\(all.count)")
    }
    func deleteMemories(forConversationID cid: UUID) {
        let all = (try? mctx.fetch(FetchDescriptor<MemoryItem>())) ?? []
        var n = 0
        for item in all where item.sourceConversationID == cid { mctx.delete(item); n += 1 }
        try? mctx.save(); MemoryLogger.log("删除会话记忆 cid=\(cid.uuidString) 条数=\(n)（全局保留）")
    }

    // MARK: - 注入组装（相关性 + 时间 + token）

    /// 根据当前问题筛选相关记忆，≤5条≤300token，自然语言事实列表。
    func buildInjection(conversationID: UUID, question: String) -> (block: String, count: Int, tokens: Int) {
        guard globalEnabled else {
            lastInjectionInfo = "全局关闭，未注入"; MemoryLogger.log("注入跳过：全局关闭")
            return ("", 0, 0)
        }
        let all = (try? mctx.fetch(FetchDescriptor<MemoryItem>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]))) ?? []
        let eligible = all.filter { $0.isEnabled && ($0.sourceConversationID == nil || $0.sourceConversationID == conversationID) }
        MemoryLogger.log("查询结果：eligible=\(eligible.count)/total=\(all.count)")

        // 相关性评分：关键词重合 + 时间衰减（越新越高）
        let qTokens = Set(tokens(question))
        let scored: [(item: MemoryItem, score: Double)] = eligible.map { m in
            let mTokens = Set(tokens(m.content))
            let overlap = qTokens.isEmpty ? 0 : Double(qTokens.intersection(mTokens).count) / Double(qTokens.union(mTokens).count)
            let age = Date().timeIntervalSince(m.updatedAt)
            let recency = max(0, 1 - age / 86400 / 30)  // 30天内衰减
            return (m, overlap * 2.0 + recency * 0.5)
        }.sorted { $0.score > $1.score }

        var selected: [MemoryItem] = []
        var totalTokens = 0
        var skipped: [String] = []
        for (item, score) in scored {
            if selected.count >= maxMemoriesPerTurn { skipped.append("\(item.id.uuidString):超每轮5条"); continue }
            let tk = tokenCount(item.content)
            if totalTokens + tk > memoryTokenLimit { skipped.append("\(item.id.uuidString):超300token(\(tk))"); continue }
            selected.append(item); totalTokens += tk
            MemoryLogger.log("选中记忆 id=\(item.id.uuidString) score=\(String(format:"%.2f",score)) tokens=\(tk) content='\(item.content)'")
        }
        // 自然语言事实列表，按时间输出
        let ordered = selected.sorted { $0.updatedAt > $1.updatedAt }
        let block = ordered.map { "• \($0.content)" }.joined(separator: "\n")
        lastInjectionInfo = "注入 \(selected.count) 条 / \(totalTokens) token；跳过 \(skipped.count) 条"
        MemoryLogger.log("注入汇总 条数=\(selected.count) tokens=\(totalTokens) 跳过=\(skipped.joined(separator:"; "))")
        return (block, selected.count, totalTokens)
    }

    /// 完整 prompt 哈希（SHA256 前16位），不保存全文（调试模式除外由 ChatVM 处理）。
    func promptHash(_ prompt: String) -> String {
        let data = Data(prompt.utf8)
        var h = [UInt8](repeating: 0, count: 32)
        _ = data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(data.count), &h) }
        return h.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    func tokenCount(_ text: String) -> Int {
        let n = bridge.tokenCount(forText: text)
        if n >= 0 { return Int(n) }
        var chinese = 0, other = 0
        for ch in text { if ch.unicodeScalars.first?.value ?? 0 > 0x4E00 { chinese += 1 } else { other += 1 } }
        return chinese + other / 4 + 1
    }
}
