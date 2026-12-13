import SwiftUI
import SwiftData

struct ChatView: View {
    @Environment(\.modelContext) private var mctx
    @Environment(AppDependencies.self) private var deps
    @Query(sort:\ChatMessage.createdAt) private var all: [ChatMessage]
    let conversation: Conversation
    @State private var vm: ChatViewModel?

    private var messages: [ChatMessage] { all.filter{ $0.conversation?.id==conversation.id } }

    var body: some View {
        Group {
            if let vm { content(vm) } else { ProgressView() }
        }
        .navigationTitle(conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea(edges: .bottom))
        .onAppear { if vm==nil { vm=ChatViewModel(ctx:mctx, conversation:conversation, deps:deps) } }
    }

    @ViewBuilder
    private func content(_ vm: ChatViewModel) -> some View {
        // iPhone 17 全面屏适配：
        // - 顶部状态条放在 safe area 内（navigation bar 下方，自动避开灵动岛）
        // - 聊天区 maxHeight:.infinity 吃满剩余空间
        // - 输入栏底部加 safeAreaInsets.bottom，避开 Home Indicator
        GeometryReader { geo in
            VStack(spacing: 0) {

                // 1) 顶部状态条
                HStack(spacing: 6) {
                    Image(systemName: "cpu").foregroundStyle(deps.isLoaded ? .green : .orange)
                    Text(deps.isLoaded ? "真实模型已加载" : "未加载模型（去模型页加载）")
                        .font(.caption)
                    Spacer()
                    if let tps=vm.lastTokensPerSecond {
                        Text(String(format:"%.1f tok/s", tps)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 36)
                .background(Color(uiColor: .systemGray6))

                // 2) 聊天区：占满
                ScrollView {
                    ScrollViewReader { proxy in
                        VStack(spacing: 10) {
                            ForEach(messages) { m in MessageBubble(m:m).id(m.id) }
                            if vm.isGenerating || !vm.streamingText.isEmpty {
                                HStack(alignment:.top) {
                                    Text(vm.streamingText.isEmpty ? "生成中…" : vm.streamingText)
                                        .font(.body)
                                        .padding(.horizontal,12).padding(.vertical,8)
                                        .background(Color(uiColor:.systemGray5))
                                        .clipShape(RoundedRectangle(cornerRadius:16))
                                    if vm.isGenerating { ProgressView().controlSize(.small) }
                                    Spacer(minLength: 40)
                                }.id("stream")
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .top)
                        .onAppear { if let l=messages.last { proxy.scrollTo(l.id, anchor:.bottom) } }
                        .onChange(of: messages.count) { _,_ in
                            if let l=messages.last { withAnimation { proxy.scrollTo(l.id, anchor:.bottom) } }
                        }
                        .onChange(of: vm.streamingText) { _,_ in proxy.scrollTo("stream", anchor:.bottom) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()

                // 3) 错误 / 诊断
                if let e=vm.errorMessage {
                    Text(e).font(.caption).foregroundStyle(.white)
                        .frame(maxWidth:.infinity, alignment:.leading)
                        .padding(8).background(.red)
                }
                if let d=vm.diagnostics {
                    ScrollView { Text(d).font(.system(size:9,design:.monospaced)).textSelection(.enabled) }
                        .frame(height: 80).background(Color(uiColor:.systemGray6))
                }

                // 4) 输入栏：底部留白避开 Home Indicator
                HStack(alignment:.bottom, spacing: 8) {
                    TextField("输入消息…", text:Binding(get:{vm.inputText},set:{vm.inputText=$0}), axis:.vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(1...5).disabled(vm.isGenerating)
                    if vm.isGenerating {
                        Button { vm.stop() } label: {
                            Image(systemName:"stop.circle.fill").font(.title).foregroundStyle(.red)
                        }.frame(width: 40)
                    } else {
                        Button { Task { await vm.send() } } label: {
                            Image(systemName:"arrow.up.circle.fill").font(.title)
                        }.disabled(!vm.canSend).frame(width: 40)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, geo.safeAreaInsets.bottom > 0 ? geo.safeAreaInsets.bottom : 8)
                .background(Color(uiColor: .systemBackground))
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea(.container, edges: .bottom)
    }
}
