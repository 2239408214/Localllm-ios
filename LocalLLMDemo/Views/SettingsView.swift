import SwiftUI

@MainActor
struct SettingsView: View {
    @ObservedObject var searchSettings: SearchSettings
    @ObservedObject var chatViewModel: ChatDemoViewModel

    @State private var showKey = false
    @State private var testStatus = ""
    @State private var isTesting = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("自动联网", isOn: $searchSettings.autoSearchEnabled)
                } header: {
                    Text("联网搜索")
                } footer: {
                    Text("开启后：问题里出现「今天 / 最新 / 价格 / 谁…」这类词时先搜索再回答；如果模型的回答里出现「我不知道 / 无法获取最新信息」，会再搜一次重答。关闭时只有输入框旁的小地球按一下才联网。")
                }

                Section {
                    Picker("搜索源", selection: $searchSettings.provider) {
                        ForEach(SearchProvider.allCases) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }

                    if searchSettings.provider == .serper {
                        HStack {
                            if showKey {
                                TextField("Serper API Key", text: $searchSettings.serperKey)
                            } else {
                                SecureField("Serper API Key", text: $searchSettings.serperKey)
                            }
                            Button {
                                showKey.toggle()
                            } label: {
                                Image(systemName: showKey ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.plain)
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    }

                    Button {
                        runTest()
                    } label: {
                        HStack {
                            Text("测试联网")
                            Spacer()
                            if isTesting { ProgressView() }
                        }
                    }
                    .disabled(isTesting)

                    if !testStatus.isEmpty {
                        Text(testStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("搜索源")
                } footer: {
                    Text("Bing 免 Key，免费但国内网络下可能不稳定。Serper 需要到 serper.dev 注册，免费额度约 2500 次。")
                }

                Section {
                    Text("联网时，你的问题会被发给搜索引擎。模型推理和对话记录仍然只在本机。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("隐私")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func runTest() {
        isTesting = true
        testStatus = "正在检索…"
        let settings = searchSettings
        let service = WebSearchService()
        Task {
            do {
                let results = try await service.search(
                    "今天北京天气",
                    provider: settings.provider,
                    serperKey: settings.serperKey
                )
                isTesting = false
                let head = results.prefix(2).map { "· \($0.title)" }.joined(separator: "\n")
                testStatus = "成功，返回 \(results.count) 条：\n\(head)"
            } catch {
                isTesting = false
                testStatus = "失败：\(error.localizedDescription)"
            }
        }
    }
}
