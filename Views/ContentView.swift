import SwiftUI

struct ContentView: View {
    @State private var path = NavigationPath()
    var body: some View {
        TabView {
            NavigationStack(path: $path) {
                ConversationListView(path: $path).navigationTitle("本地大模型")
            }.tabItem { Label("对话", systemImage:"bubble.left.and.bubble.right") }
            NavigationStack { ModelPickerView().navigationTitle("模型") }
                .tabItem { Label("模型", systemImage:"cpu") }
            NavigationStack { SettingsView().navigationTitle("设置") }
                .tabItem { Label("设置", systemImage:"gearshape") }
        }
    }
}
