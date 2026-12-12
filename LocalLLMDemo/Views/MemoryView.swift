import SwiftUI

@MainActor
struct MemoryView: View {
    @ObservedObject var memoryStore: MemoryStore
    @State private var draft: String = ""
    @State private var showClearConfirm = false

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .bottom, spacing: 8) {
                        TextField("例如：我在做一个 iOS 本地大模型 App", text: $draft, axis: .vertical)
                            .lineLimit(1...3)
                        Button {
                            addDraft()
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 24))
                        }
                        .buttonStyle(.plain)
                        .disabled(trimmedDraft.isEmpty)
                    }
                } header: {
                    Text("新增记忆")
                } footer: {
                    Text("一句话一条，最好写「事实」而不是「对话」。比如「我用中文交流」「我在学 Swift」。")
                }

                Section {
                    if memoryStore.items.isEmpty {
                        Text("还没有记忆。生成时模型看到的就是空白。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(memoryStore.items) { item in
                        row(for: item)
                    }
                } header: {
                    Text("已记住 \(memoryStore.items.count) 条")
                } footer: {
                    Text("每轮对话会把启用中的记忆拼进 system prompt，只影响这一轮，不改模型权重。关掉开关就暂时不用这条。")
                }
            }
            .navigationTitle("记忆")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label("清空全部", systemImage: "trash")
                    }
                    .disabled(memoryStore.items.isEmpty)
                }
            }
            .confirmationDialog("删除全部记忆？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("全部删除", role: .destructive) { memoryStore.removeAll() }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func row(for item: MemoryItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text)
                    .font(.subheadline)
                    .foregroundStyle(item.enabled ? Color.primary : Color.secondary)
                Text(item.createdAt.formatted(date: .numeric, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(
                get: { item.enabled },
                set: { memoryStore.setEnabled(item, $0) }
            ))
            .labelsHidden()
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                memoryStore.remove(item)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func addDraft() {
        if memoryStore.add(trimmedDraft) {
            draft = ""
        }
    }
}
