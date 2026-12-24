import SwiftUI

struct ChatEmptyStateView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 20)

            ZStack {
                Circle()
                    .fill(JPTheme.accent.opacity(0.08))
                    .frame(width: 112, height: 112)
                Circle()
                    .fill(JPTheme.accent.opacity(0.06))
                    .frame(width: 84, height: 84)
                BrandMark(size: 58)
            }

            VStack(spacing: 8) {
                Text("Your job search copilot")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                Text("Plan roles, tailor applications, and review every tool before it runs — all from a native macOS workspace.")
                    .font(.system(size: 14))
                    .foregroundColor(JPTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .frame(maxWidth: 470)
            }

            HStack(spacing: 9) {
                featureChip(icon: "lock.shield.fill", text: "Local-first")
                featureChip(icon: "checkmark.shield.fill", text: "Approval-gated tools")
                featureChip(icon: "bolt.fill", text: "Streaming replies")
            }

            Button {
                Task { await model.createConversation() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                    Text("New conversation")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 20)
                .frame(height: 38)
                .background(Capsule().fill(JPTheme.accentGradient))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)

            Text(footerLine)
                .font(.system(size: 11))
                .foregroundColor(JPTheme.tertiaryText)

            Spacer(minLength: 20)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerLine: String {
        let provider = settings.provider
        guard provider.isLive else {
            return "Offline mock agent · choose Gemini, OpenRouter, OpenCode or a custom key in Settings (⌘,)"
        }
        guard settings.isActiveProviderReady else {
            return "\(provider.displayName) needs setup · open Settings → Providers (⌘,)"
        }
        return "\(provider.displayName) · \(settings.activeModelDisplay) · Change provider in Settings (⌘,)"
    }

    private func featureChip(icon: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(JPTheme.accent)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(JPTheme.secondaryText)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            Capsule()
                .stroke(JPTheme.hairline, lineWidth: 1)
        )
    }
}
