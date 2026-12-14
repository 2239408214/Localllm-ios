import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(\.modelContext) private var mctx
    @Environment(AppDependencies.self) private var deps
    @State private var chatPath = NavigationPath()
    var body: some View {
        TabView {
            NavigationStack(path: $chatPath) {
                ConversationListView(path: $chatPath).navigationTitle("本地大模型")
            }
            .tabItem { Label("对话", systemImage: "bubble.left.and.bubble.right") }

            NavigationStack { ModelPickerView().navigationTitle("模型") }
                .tabItem { Label("模型", systemImage: "cpu") }

            NavigationStack { MemoryListView().navigationTitle("记忆") }
                .tabItem { Label("记忆", systemImage: "brain") }

            NavigationStack { SettingsView().navigationTitle("设置") }
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .tint(.blue)
        .onAppear {
            if deps.memory == nil {
                deps.memory = MemoryViewModel(mctx: mctx, bridge: deps.bridge, settings: deps.settings)
                MemoryLogger.log("App 启动，记忆系统就绪")
            }
        }
    }
}
