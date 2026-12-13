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
        .navigationTitle(conversation.title).navigationBarTitleDisplayMode(.inline)
        .onAppear { if vm==nil { vm=ChatViewModel(ctx:mctx, conversation:conversation, deps:deps) } }
    }

    @ViewBuilder
    private func content(_ vm: ChatViewModel) -> some View {
        VStack(spacing:0) {
            HStack {
                Image(systemName: deps.isLoaded ? "cpu" : "cpu").foregroundStyle(deps.isLoaded ? .green : .orange)
                Text(deps.isLoaded ? "真实模型已加载" : "未加载模型（去模型页）").font(.caption)
                Spacer()
                if let tps=vm.lastTokensPerSecond { Text(String(format:"%.1f tok/s", tps)).font(.caption2).foregroundStyle(.secondary) }
            }
            .padding(.horizontal).padding(.vertical,6).background(Color(uiColor:.systemGray6))
            ScrollViewReader { p in
                ScrollView {
                    LazyVStack(spacing:10) {
                        ForEach(messages) { m in MessageBubble(m:m).id(m.id) }
                        if vm.isGenerating || !vm.streamingText.isEmpty {
                            HStack { Text(vm.streamingText.isEmpty ? "生成中…" : vm.streamingText).font(.body)
                                .padding(8).background(Color(uiColor:.systemGray5)).clipShape(RoundedRectangle(cornerRadius:16))
                                Spacer(minLength:40) }.id("stream")
                        }
                    }.padding()
                }
                .onAppear { if let l=messages.last { p.scrollTo(l.id, anchor:.bottom) } }
                .onChange(of: messages.count) { _,_ in if let l=messages.last { withAnimation{p.scrollTo(l.id, anchor:.bottom)} } }
                .onChange(of: vm.streamingText) { _,_ in p.scrollTo("stream", anchor:.bottom) }
            }
            Divider()
            HStack(alignment:.bottom) {
                TextField("输入消息…", text:Binding(get:{vm.inputText},set:{vm.inputText=$0}), axis:.vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...5).disabled(vm.isGenerating)
                if vm.isGenerating {
                    Button { vm.stop() } label: { Image(systemName:"stop.circle.fill").font(.title).foregroundStyle(.red) }
                } else {
                    Button { Task { await vm.send() } } label: { Image(systemName:"arrow.up.circle.fill").font(.title) }
                        .disabled(!vm.canSend)
                }
            }.padding().background(.bar)
            if let e=vm.errorMessage { Text(e).font(.caption).foregroundStyle(.white).padding(8).background(.red) }
            if let d=vm.diagnostics { ScrollView { Text(d).font(.system(size:9,design:.monospaced)).textSelection(.enabled) }.frame(maxHeight:120).background(Color(uiColor:.systemGray6)) }
        }
    }
}
