import SwiftUI
import SwiftData

@main
struct LocalLLMApp: App {
    @State private var deps = AppDependencies()
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(deps)
                .task {
                    // 启动后自动加载上次使用的模型（文件仍在时）
                    await deps.autoLoadLastModel()
                }
        }
        // 轻量迁移：新增 MemoryItem 与 ChatMessage.status，由 SwiftData 自动处理，不改现有会话/消息。
        .modelContainer(for: [Conversation.self, ChatMessage.self, MemoryItem.self])
    }
}
