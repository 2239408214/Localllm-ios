import SwiftUI
import SwiftData

struct MemoryListView: View {
    @Environment(\.modelContext) private var mctx
    @Environment(AppDependencies.self) private var deps
    @Query(sort: \MemoryItem.updatedAt, order: .reverse) private var items: [MemoryItem]
    @State private var editing: MemoryItem?
    @State private var editText = ""
    @State private var showClearConfirm = false

    private var mem: MemoryViewModel? { deps.memory }

    var body: some View {
        List {
            Section("设置") {
                Toggle("启用长期记忆", isOn: .init(
                    get: { mem?.globalEnabled ?? true },
                    set: { mem?.globalEnabled = $0 }))
                Toggle("调试：保存完整 Prompt", isOn: .init(
                    get: { mem?.debugSavePrompt ?? false },
                    set: { mem?.debugSavePrompt = $0 }))
                Text("记忆总 token 上限 300；每轮最多注入 5 条。全局记忆对所有会话生效，会话记忆仅本会话可见。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("记忆列表（\(items.count)）") {
                if items.isEmpty {
                    Text("暂无记忆。对话中说「记住……」并确认后会出现在这里。")
                        .foregroundStyle(.secondary)
                }
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: item.isEnabled ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(item.isEnabled ? .green : .secondary)
                                .onTapGesture { item.isEnabled.toggle(); try? mctx.save() }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.summary.isEmpty ? item.content : item.summary).font(.body)
                                if !item.summary.isEmpty { Text(item.content).font(.caption2).foregroundStyle(.secondary) }
                            }
                        }
                        HStack {
                            Text(item.sourceConversationID == nil ? "全局" : "会话记忆")
                            Text("·")
                            Text(item.memoryType)
                            Text("·")
                            Text(item.updatedAt, format: .dateTime.month().day().hour().minute())
                        }
                        .font(.caption2).foregroundStyle(.tertiary)
                        HStack(spacing: 16) {
                            Button("编辑") { editing = item; editText = item.content }
                            Button("删除", role: .destructive) { mem?.deleteMemory(item) }
                        }.font(.caption)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                Button("清空全部记忆", role: .destructive) { showClearConfirm = true }
            }
            Section("最近注入") {
                Text(mem?.lastInjectionInfo ?? "暂无").font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .alert("确认清空", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空全部", role: .destructive) { mem?.clearAll() }
        } message: {
            Text("将删除全部记忆（含全局与会话记忆），不可恢复。")
        }
        .sheet(item: $editing) { item in
            NavigationStack {
                VStack(spacing: 12) {
                    TextEditor(text: $editText)
                        .textFieldStyle(.roundedBorder)
                        .frame(minHeight: 120)
                        .padding()
                    Spacer()
                }
                .navigationTitle("编辑记忆")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { editing = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { mem?.updateMemory(item, content: editText); editing = nil }
                    }
                }
            }
        }
    }
}
