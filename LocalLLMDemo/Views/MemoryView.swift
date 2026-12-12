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
                    Toggle(isOn: $memoryStore.autoExtractEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自动记忆")
                            Text("每轮回答后自动挑出值得记住的信息，下次相关时自动用上")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("记忆只影响 prompt，不改模型权重。关掉后不再自动学习，已有记忆也不再注入。")
                }

                Section {
                    if memoryStore.items.isEmpty {
                        Text(memoryStore.autoExtractEnabled
                             ? "还没有记忆。多聊几句，它自己会挑。"
                             : "自动记忆已关闭。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(memoryStore.items) { item in
                        row(for: item)
                    }
                } header: {
                    Text("已记住 \(memoryStore.items.count) 条 · 启用 \(memoryStore.enabledCount) 条")
                } footer: {
                    Text("点条目右侧的图钉：钉住的每条都会注入；没钉的只在和当前问题相关时才会被捞出来。")
                }

                Section {
                    HStack(alignment: .bottom, spacing: 8) {
                        TextField("也可以手动补一条，例如：我是做后端的", text: $draft, axis: .vertical)
                            .lineLimit(1...3)
                        Button {
                            if memoryStore.addManual(trimmedDraft) { draft = "" }
                        } label: {
                            Image(systemName: "plus.circle.fill").font(.system(size: 24))
                        }
                        .buttonStyle(.plain)
                        .disabled(trimmedDraft.isEmpty)
                    }
                } header: {
                    Text("手动补充（可选）")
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
            VStack(alignment: .leading, spacing: 4) {
                Text(item.text)
                    .font(.subheadline)
                    .foregroundStyle(item.enabled ? Color.primary : Color.secondary)
                HStack(spacing: 6) {
                    Text(item.autoExtracted ? "自动" : "手动")
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.12))
                        .clipShape(Capsule())
                    Text(item.createdAt.formatted(date: .numeric, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 4)
            Button {
                memoryStore.setPinned(item, !item.pinned)
            } label: {
                Image(systemName: item.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(item.pinned ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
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
            Button {
                memoryStore.setPinned(item, !item.pinned)
            } label: {
                Label(item.pinned ? "取消钉住" : "钉住", systemImage: item.pinned ? "pin.slash" : "pin")
            }
            .tint(.orange)
        }
    }
}
