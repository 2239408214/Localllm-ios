import SwiftUI

@MainActor
struct ContentView: View {
    @StateObject private var downloader: HFModelDownloadManager
    @StateObject private var chatViewModel: ChatDemoViewModel

    init() {
        let sharedDownloader = HFModelDownloadManager()
        _downloader = StateObject(wrappedValue: sharedDownloader)
        _chatViewModel = StateObject(wrappedValue: ChatDemoViewModel(downloader: sharedDownloader))
    }

    var body: some View {
        TabView {
            ChatDemoView(viewModel: chatViewModel)
                .tabItem { Label("对话", systemImage: "bubble.left.and.bubble.right") }

            ModelDownloadView(downloader: downloader, chatViewModel: chatViewModel)
                .tabItem { Label("模型", systemImage: "square.and.arrow.down") }

            MemoryView(memoryStore: chatViewModel.memoryStore)
                .tabItem { Label("记忆", systemImage: "brain") }

            SettingsView(
                searchSettings: chatViewModel.searchSettings,
                chatViewModel: chatViewModel,
                knowledgeBase: chatViewModel.knowledgeBase
            )
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
    }
}
