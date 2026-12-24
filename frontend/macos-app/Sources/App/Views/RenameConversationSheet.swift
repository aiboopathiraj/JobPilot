import SwiftUI

struct RenameConversationSheet: View {
    let conversation: Conversation
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @FocusState private var fieldFocused: Bool

    init(conversation: Conversation, onSave: @escaping (String) -> Void) {
        self.conversation = conversation
        self.onSave = onSave
        _title = State(initialValue: conversation.title)
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                BrandMark(size: 28)
                Text("Rename conversation")
                    .font(.system(size: 16, weight: .semibold))
            }
            Text("Choose a short title you'll recognize in the sidebar.")
                .font(.system(size: 12))
                .foregroundColor(JPTheme.secondaryText)

            TextField("Conversation title", text: $title)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .onSubmit { save() }

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Save") {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedTitle.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 390)
        .onAppear {
            DispatchQueue.main.async {
                fieldFocused = true
            }
        }
    }

    private func save() {
        guard !trimmedTitle.isEmpty else { return }
        onSave(trimmedTitle)
        dismiss()
    }
}
