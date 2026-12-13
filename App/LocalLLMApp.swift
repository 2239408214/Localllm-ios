import SwiftUI
import SwiftData

@main
struct LocalLLMApp: App {
    @State private var deps = AppDependencies()
    var body: some Scene {
        WindowGroup {
            ContentView().environment(deps)
        }
        .modelContainer(for: [Conversation.self, ChatMessage.self])
    }
}
