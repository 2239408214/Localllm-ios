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
    var conversation: Conversation?
    init(id: UUID = UUID(), role: String = "user", content: String = "", createdAt: Date = Date(),
         tokenCount: Int = 0, elapsed: Double = 0) {
        self.id=id; self.role=role; self.content=content; self.createdAt=createdAt
        self.tokenCount=tokenCount; self.elapsed=elapsed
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
