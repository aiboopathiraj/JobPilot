import SwiftUI

struct MessageRowView: View {
    let message: ChatMessage
    @ObservedObject var session: ChatSession
    let canRetry: Bool

    var body: some View {
        if message.role == .user {
            userRow
        } else {
            assistantRow
        }
    }

    // MARK: - User

    private var userRow: some View {
        HStack(alignment: .top, spacing: 0) {
            Spacer(minLength: 88)
            VStack(alignment: .trailing, spacing: 4) {
                Text(message.text)
                    .font(.system(size: 14))
                    .foregroundColor(.white)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: JPTheme.bubbleRadius, style: .continuous)
                            .fill(JPTheme.accentGradient)
                    )
                Text(JPFormat.relativeShort(message.createdAt))
                    .font(.system(size: 10))
                    .foregroundColor(JPTheme.tertiaryText)
                    .padding(.trailing, 4)
            }
        }
    }

    // MARK: - Assistant

    private var assistantRow: some View {
        HStack(alignment: .top, spacing: 11) {
            BrandMark(size: 28)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Text("JobPilot")
                        .font(.system(size: 12, weight: .semibold))
                    Text(JPFormat.relativeShort(message.createdAt))
                        .font(.system(size: 10))
                        .foregroundColor(JPTheme.tertiaryText)
                    Spacer(minLength: 0)
                }

                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.system(size: 14))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if message.text.isEmpty && message.toolCalls.isEmpty && message.status == .streaming {
                    TypingIndicatorView()
                } else if message.text.isEmpty && message.toolCalls.isEmpty && message.status == .complete {
                    Text("No text response.")
                        .font(.system(size: 13))
                        .foregroundColor(JPTheme.secondaryText)
                }

                ForEach(message.toolCalls) { toolCall in
                    ToolApprovalCard(toolCall: toolCall, session: session, messageID: message.id)
                }

                statusFooter
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var statusFooter: some View {
        if message.status == .failed || message.status == .interrupted {
            statusCallout(
                icon: "exclamationmark.triangle.fill",
                tint: JPTheme.danger,
                title: message.status == .interrupted ? "Response interrupted" : "Run failed",
                detail: message.errorMessage ?? "JobPilot closed before this reply finished. Retry to run the same prompt again.",
                showRetry: canRetry
            )
        } else if message.status == .cancelled {
            statusCallout(
                icon: "stop.circle.fill",
                tint: JPTheme.secondaryText,
                title: "Response stopped",
                detail: message.text.isEmpty ? "Stopped before any text arrived. Retry to run the same prompt again." : "You stopped this reply. Retry to generate it again.",
                showRetry: canRetry
            )
        }
    }

    private func statusCallout(
        icon: String,
        tint: Color,
        title: String,
        detail: String,
        showRetry: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(tint)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundColor(JPTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if showRetry {
                Button {
                    session.retryLast()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .bold))
                        Text("Retry")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundColor(JPTheme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(JPTheme.accent.opacity(0.11)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Run this prompt again")
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tint.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(tint.opacity(0.20), lineWidth: 1)
        )
    }
}

struct TypingIndicatorView: View {
    @State private var animating = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(JPTheme.accent.opacity(0.90))
                    .frame(width: 6, height: 6)
                    .scaleEffect(animating ? 1.0 : 0.45)
                    .opacity(animating ? 1.0 : 0.35)
                    .animation(
                        Animation.easeInOut(duration: 0.55)
                            .repeatForever(autoreverses: true)
                            .delay(Double(index) * 0.16),
                        value: animating
                    )
            }
            Text("Thinking")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(JPTheme.secondaryText)
                .padding(.leading, 2)
        }
        .onAppear {
            animating = true
        }
    }
}
