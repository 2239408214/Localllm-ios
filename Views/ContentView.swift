import SwiftUI

/// 从头重写的根布局：TabView + 三个独立 NavigationStack。
struct ContentView: View {
    @State private var chatPath = NavigationPath()
    var body: some View {
        TabView {
            NavigationStack(path: $chatPath) {
                ConversationListView(path: $chatPath)
                    .navigationTitle("本地大模型")
            }
            .tabItem { Label("对话", systemImage: "bubble.left.and.bubble.right") }

            NavigationStack {
                ModelPickerView().navigationTitle("模型")
            }
            .tabItem { Label("模型", systemImage: "cpu") }

            NavigationStack {
                SettingsView().navigationTitle("设置")
            }
            .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .tint(.blue)
    }
}
