import Foundation
import SwiftData

@Model
final class Conversation {
    var id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var modelPath: String?
    @Relationship(deleteRule: .cascade, inverse: \ChatMessage.conversation)
    var messages: [ChatMessage]
    init(id: UUID = UUID(), title: String = "新对话", createdAt: Date = Date(),
         updatedAt: Date = Date(), modelPath: String? = nil, messages: [ChatMessage] = []) {
        self.id=id; self.title=title; self.createdAt=createdAt
        self.updatedAt=updatedAt; self.modelPath=modelPath; self.messages=messages
    }
    var modelName: String? {
        guard let p=modelPath, !p.isEmpty else { return nil }
        return (p as NSString).lastPathComponent
    }
}

@Model
final class ChatMessage {
    var id: UUID
    var role: String
    var content: String
    var createdAt: Date
    var tokenCount: Int
    var elapsed: Double
    var status: String?   // streaming / completed / cancelled / failed（nil=completed，轻量迁移）
    var conversation: Conversation?
    init(id: UUID = UUID(), role: String = "user", content: String = "", createdAt: Date = Date(),
         tokenCount: Int = 0, elapsed: Double = 0, status: String? = nil) {
        self.id=id; self.role=role; self.content=content; self.createdAt=createdAt
        self.tokenCount=tokenCount; self.elapsed=elapsed; self.status=status
    }
}

/// 长期记忆。sourceConversationID == nil 表示全局记忆，否则为会话记忆。
@Model
final class MemoryItem {
    var id: UUID
    var content: String      // 完整事实，例如"用户让助手记住数字 8888"
    var summary: String      // 短摘要，用于展示/匹配
    var createdAt: Date
    var updatedAt: Date
    var isEnabled: Bool
    var sourceConversationID: UUID?
    var sourceMessageID: UUID?
    var memoryType: String   // "fact" / "preference" / "plan" / "note"
    init(id: UUID = UUID(), content: String = "", summary: String = "",
         createdAt: Date = Date(), updatedAt: Date = Date(),
         isEnabled: Bool = true, sourceConversationID: UUID? = nil, sourceMessageID: UUID? = nil,
         memoryType: String = "fact") {
        self.id=id; self.content=content; self.summary=summary
        self.createdAt=createdAt; self.updatedAt=updatedAt
        self.isEnabled=isEnabled; self.sourceConversationID=sourceConversationID
        self.sourceMessageID=sourceMessageID; self.memoryType=memoryType
    }
}

struct LocalModel: Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var url: URL
    var size: Int64
    var importedAt: Date
}

struct GenerationParameters: Sendable {
    var contextLength: Int = 2048
    var maxTokens: Int = 256
    var temperature: Float = 0.7
    var topP: Float = 0.9
    var gpuLayers: Int = 0
}
