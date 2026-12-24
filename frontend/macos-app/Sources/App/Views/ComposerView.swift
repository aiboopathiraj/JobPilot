import SwiftUI

struct ComposerView: View {
    @ObservedObject var session: ChatSession
    @EnvironmentObject private var model: AppModel
    @State private var isFocused = false

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    if session.draft.isEmpty {
                        Text("Message JobPilot…  Try /tool or /fail")
                            .font(.system(size: 13.5))
                            .foregroundColor(JPTheme.tertiaryText)
                            .padding(.top, 8)
                            .padding(.leading, 9)
                            .allowsHitTesting(false)
                    }

                    ComposerTextView(
                        text: $session.draft,
                        focusToken: model.composerFocusRequest,
                        onSend: { submit() },
                        onFocusChange: { focused in
                            DispatchQueue.main.async {
                                isFocused = focused
                            }
                        }
                    )
                    .frame(height: 64)
                }
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            isFocused ? JPTheme.accent.opacity(0.70) : JPTheme.hairline,
                            lineWidth: isFocused ? 1.5 : 1
                        )
                )
                .shadow(color: Color.black.opacity(0.04), radius: 3, x: 0, y: 1)

                if session.isRunActive {
                    Button {
                        session.stop()
                    } label: {
                        actionCircle(icon: "stop.fill", enabled: true, gradient: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop generating")
                    .keyboardShortcut(".", modifiers: .command)
                    .help("Stop generating (⌘.)")
                    .padding(.bottom, 13)
                } else {
                    Button {
                        submit()
                    } label: {
                        actionCircle(icon: "arrow.up", enabled: session.canSend, gradient: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(!session.canSend)
                    .accessibilityLabel("Send message")
                    .help("Send (⌘↩)")
                    .padding(.bottom, 13)
                }
            }

            HStack(spacing: 4) {
                Text("⌘↩ to send · Return for a new line")
                    .font(.system(size: 10.5))
                    .foregroundColor(JPTheme.tertiaryText)
                Spacer(minLength: 8)
                Image(systemName: "lock.shield")
                    .font(.system(size: 10))
                    .foregroundColor(JPTheme.tertiaryText)
                Text("Sensitive tools ask first")
                    .font(.system(size: 10.5))
                    .foregroundColor(JPTheme.tertiaryText)
            }
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background(JPTheme.chatBackground)
    }

    private func actionCircle(icon: String, enabled: Bool, gradient: Bool) -> some View {
        ZStack {
            if gradient {
                Circle().fill(JPTheme.accentGradient)
            } else {
                Circle().fill(JPTheme.stopFill)
            }
            Image(systemName: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.white)
        }
        .frame(width: 38, height: 38)
        .opacity(enabled ? 1.0 : 0.30)
        .contentShape(Circle())
    }

    private func submit() {
        guard session.canSend else { return }
        session.send()
        // Re-focus the editor after a mouse click on the send button too.
        model.composerFocusRequest = UUID()
    }
}
