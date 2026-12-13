import SwiftUI

struct MessageBubble: View {
    let m: ChatMessage
    var body: some View {
        HStack(alignment:.top) {
            if m.role=="user" { Spacer(minLength:40) }
            Text(m.content).font(.body)
                .padding(.horizontal,12).padding(.vertical,8)
                .background(m.role=="user" ? Color.accentColor : Color(uiColor:.systemGray5))
                .foregroundStyle(m.role=="user" ? .white : .primary)
                .clipShape(RoundedRectangle(cornerRadius:16))
                .textSelection(.enabled)
            if m.role != "user" { Spacer(minLength:40) }
        }
    }
}
