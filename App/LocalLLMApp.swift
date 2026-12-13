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
        .modelContainer(for: [Conversation.self, ChatMessage.self])
    }
}
