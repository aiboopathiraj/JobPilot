import SwiftUI

struct ConversationRowView: View {
    let conversation: Conversation
    let onRename: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(JPTheme.accent.opacity(0.11))
                    .frame(width: 28, height: 28)
                Image(systemName: conversation.title == "New Chat" ? "plus.bubble.fill" : "bubble.left.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(JPTheme.accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(conversation.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("Updated \(JPFormat.relativeShort(conversation.updatedAt))")
                    .font(.system(size: 10.5))
                    .foregroundColor(JPTheme.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            Menu {
                Button("Rename…", action: onRename)
                Divider()
                Button("Delete…", action: onDelete)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(JPTheme.secondaryText)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(isHovering ? 1.0 : 0.45)
            .accessibilityLabel("Actions for \(conversation.title)")
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
