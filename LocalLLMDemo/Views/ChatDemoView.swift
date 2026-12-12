import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
struct ChatDemoView: View {
    @ObservedObject var viewModel: ChatDemoViewModel
    @State private var showFilePicker = false
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                statusBar
                Divider()
                messageList
                Divider()
                inputBar
            }
            .navigationTitle("本地 LLM")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showFilePicker = true
                    } label: {
                        Label("导入", systemImage: "folder")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            showClearConfirm = true
                        } label: {
                            Label("清空对话", systemImage: "trash")
                        }
                        .disabled(viewModel.messages.isEmpty)

                        Button {
                            viewModel.unloadModel()
                        } label: {
                            Label("卸载模型", systemImage: "eject")
                        }
                        .disabled(!viewModel.isModelLoaded)

                        Button {
                            viewModel.loadDefaultModelIfExists()
                        } label: {
                            Label("重新加载模型", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .onAppear {
                viewModel.loadDefaultModelIfExists()
            }
            .fileImporter(
                isPresented: $showFilePicker,
                allowedContentTypes: [.data, .item],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        viewModel.importAndLoadModel(from: url)
                    }
                case .failure(let error):
                    viewModel.statusText = "选择文件失败：\(error.localizedDescription)"
                }
            }
            .confirmationDialog("清空当前对话？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清空", role: .destructive) { viewModel.clearConversation() }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(viewModel.isModelLoaded ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
            Text(viewModel.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(viewModel.modelDetailText)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color(uiColor: .secondarySystemBackground))
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if viewModel.messages.isEmpty {
                        emptyHint
                    }
                    ForEach(viewModel.messages) { message in
                        messageRow(message)
                            .id(message.id)
                    }
                }
                .padding(14)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: viewModel.messages.last?.content) { _ in
                guard let lastID = viewModel.messages.last?.id else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
            }
        }
    }

    private var emptyHint: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(viewModel.isModelLoaded ? "模型就绪，开始聊吧" : "先到「模型」页下载或导入一个 .gguf")
                .font(.subheadline.bold())
            Text("全部推理都在本机完成：断网可用，内容不出设备。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 40)
    }

    @ViewBuilder
    private func messageRow(_ message: ChatMessage) -> some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 4) {
            bubble(for: message)
            if message.role == .assistant,
               let sources = viewModel.sourcesByMessage[message.id], !sources.isEmpty {
                sourceList(sources)
            }
        }
    }

    @ViewBuilder
    private func sourceList(_ sources: [WebSearchResult]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("参考资料")
                .font(.caption2)
                .foregroundStyle(.secondary)
            ForEach(sources.prefix(5)) { result in
                if let url = URL(string: result.url) {
                    Link(destination: url) {
                        Text("· \(result.title)")
                            .font(.caption2)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 24)
    }

    @ViewBuilder
    private func bubble(for message: ChatMessage) -> some View {
        HStack {
            if message.role == .user { Spacer(minLength: 48) }
            Text(message.content.isEmpty ? "…" : message.content)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    message.role == .user
                        ? Color.accentColor
                        : Color(uiColor: .secondarySystemBackground)
                )
                .foregroundStyle(message.role == .user ? Color.white : Color.primary)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contextMenu {
                    Button {
                        viewModel.remember(message)
                    } label: {
                        Label("记住这条", systemImage: "brain")
                    }
                    .disabled(viewModel.memoryStore.items.contains { $0.text == message.content })

                    Button {
                        UIPasteboard.general.string = message.content
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                    }
                }
            if message.role == .assistant { Spacer(minLength: 48) }
        }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Button {
                viewModel.forceSearchNext.toggle()
            } label: {
                Image(systemName: viewModel.forceSearchNext ? "globe.americas.fill" : "globe")
                    .font(.system(size: 21))
                    .foregroundStyle(viewModel.forceSearchNext ? Color.accentColor : Color.secondary)
            }
            .padding(.bottom, 6)

            TextField("输入消息…", text: $viewModel.inputText, axis: .vertical)
                .lineLimit(1...5)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .submitLabel(.send)

            if viewModel.isGenerating {
                Button {
                    viewModel.stopGenerating()
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.red)
                }
            } else {
                Button {
                    viewModel.sendMessage()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(viewModel.canSend ? Color.accentColor : Color.gray.opacity(0.4))
                }
                .disabled(!viewModel.canSend)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
