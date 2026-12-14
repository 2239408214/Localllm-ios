import SwiftUI
import SwiftData

/// 从头重写的聊天页：极简确定布局，不用 GeometryReader / safeAreaInset。
/// VStack 三段：状态条(固定) + 消息区( Flexible ) + 输入栏(固定)。
struct ChatView: View {
    @Environment(\.modelContext) private var mctx
    @Environment(AppDependencies.self) private var deps
    @Query(sort: \ChatMessage.createdAt) private var all: [ChatMessage]
    let conversation: Conversation
    @State private var vm: ChatViewModel?

    private var messages: [ChatMessage] { all.filter { $0.conversation?.id == conversation.id } }

    var body: some View {
        VStack(spacing: 0) {
            statusBar
            messageArea
            if let vm, let pending = vm.pendingMemory {
                VStack(alignment: .leading, spacing: 8) {
                    Text("待保存记忆：\(pending.content)")
                        .font(.caption)
                    HStack(spacing: 12) {
                        Button("保存") { vm.confirmPendingMemory() }
                        Button("取消", role: .cancel) { vm.cancelPendingMemory() }
                    }.font(.caption)
                }
                .padding(10)
                .background(Color.yellow.opacity(0.15))
            }
            inputBar
        }
        .navigationTitle(conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if vm == nil { vm = ChatViewModel(ctx: mctx, conversation: conversation, deps: deps) }
        }
    }

    // 顶部状态条：固定 32pt
    private var statusBar: some View {
        HStack(spacing: 6) {
            Circle().fill(deps.isLoaded ? Color.green : Color.orange).frame(width: 8, height: 8)
            Text(deps.isLoaded ? "模型已加载 · 真实推理" : "未加载模型（去「模型」页加载）")
                .font(.caption)
            if deps.settings.breakArmorEnabled {
                Text("破甲开启").font(.caption2).bold().foregroundColor(.red)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.red.opacity(0.15)).cornerRadius(6)
            }
            Spacer()
            if let vm, let tps = vm.lastTokensPerSecond {
                Text(String(format: "%.1f tok/s", tps)).font(.caption2).foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(Color(.systemGray6))
    }

    // 消息区：唯一 flexible 区域，占满剩余高度
    private var messageArea: some View {
        ScrollView {
            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(messages) { m in
                        MessageBubble(m: m).id(m.id)
                    }
                    if let vm, vm.isGenerating || !vm.streamingText.isEmpty {
                        HStack {
                            Text(vm.streamingText.isEmpty ? "生成中…" : vm.streamingText)
                                .font(.body).padding(10)
                                .background(Color(.systemGray5))
                                .cornerRadius(14)
                            if vm.isGenerating { ProgressView().small }
                            Spacer(minLength: 30)
                        }.id("stream")
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onAppear { if let l = messages.last { proxy.scrollTo(l.id, anchor: .bottom) } }
                .onChange(of: messages.count) { _, _ in
                    if let l = messages.last { withAnimation { proxy.scrollTo(l.id, anchor: .bottom) } }
                }
                .onChange(of: vm?.streamingText) { _, _ in proxy.scrollTo("stream", anchor: .bottom) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }

    // 输入栏：固定底部
    private var inputBar: some View {
        VStack(spacing: 0) {
            if let vm, let e = vm.errorMessage {
                Text(e).font(.caption).foregroundColor(.white).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6).background(Color.red)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("输入消息…", text: Binding(
                    get: { vm?.inputText ?? "" },
                    set: { vm?.inputText = $0 }
                ), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .disabled(vm?.isGenerating ?? true)

                if let vm, vm.isGenerating {
                    Button { vm.stop() } label: {
                        Image(systemName: "stop.circle.fill").font(.title).foregroundColor(.red)
                    }
                } else {
                    Button { if let vm { Task { await vm.send() } } } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.title)
                    }.disabled(!(vm?.canSend ?? false))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Color(.systemBackground))
    }
}

extension ProgressView {
    var small: some View { self.controlSize(.small) }
}
