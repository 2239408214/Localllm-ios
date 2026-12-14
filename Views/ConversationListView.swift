import SwiftUI
import SwiftData

struct ConversationListView: View {
    @Environment(\.modelContext) private var mctx
    @Environment(AppDependencies.self) private var deps
    @Query(sort:\Conversation.updatedAt, order:.reverse) private var items: [Conversation]
    @Binding var path: NavigationPath

    var body: some View {
        List {
            ForEach(items) { c in
                Button { path.append(c.id) } label: {
                    VStack(alignment:.leading, spacing:4) {
                        Text(c.title).font(.headline).foregroundStyle(.primary)
                        Text(c.updatedAt, format:.dateTime.month().day().hour().minute())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain)
            }
            .onDelete { off in
                for i in off {
                    let c = items[i]
                    // 删除会话时：同时删除该会话的会话记忆，全局记忆保留。
                    deps.memory?.deleteMemories(forConversationID: c.id)
                    mctx.delete(c)
                }
                try? mctx.save()
            }
        }
        .overlay { if items.isEmpty { ContentUnavailableView("暂无会话", systemImage:"bubble.left.and.bubble.right", description: Text("点右上角 ＋ 新建")) } }
        .toolbar { ToolbarItem(placement:.topBarTrailing) {
            Button { let c=Conversation(); mctx.insert(c); try? mctx.save(); path.append(c.id) } label: { Label("新建", systemImage:"plus") }
        } }
        .navigationDestination(for: UUID.self) { id in
            if let c = items.first(where:{$0.id==id}) { ChatView(conversation:c) }
        }
    }
}
