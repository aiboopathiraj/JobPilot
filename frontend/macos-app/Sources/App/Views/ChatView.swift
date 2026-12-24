import SwiftUI

struct ChatView: View {
    @ObservedObject var session: ChatSession
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            if let notice = session.persistenceNotice {
                persistenceNoticeBar(notice)
            }
            ComposerView(session: session)
        }
        .background(JPTheme.chatBackground)
        .task {
            await session.loadIfNeeded()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title(for: session.conversationID))
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusTint)
                        .frame(width: 6, height: 6)
                    Text(statusText)
                        .font(.system(size: 11))
                        .foregroundColor(JPTheme.secondaryText)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            StatusPill(text: providerPillText, icon: providerPillIcon, tint: providerPillTint)
                .help(providerPillHelp)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 11)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.55))
    }

    private var providerPillText: String {
        let provider = settings.provider
        guard provider.isLive else { return "Mock agent" }
        guard settings.isActiveProviderReady else { return "\(provider.shortName) · setup needed" }
        return "\(provider.shortName) · \(settings.activeModelDisplay)"
    }

    private var providerPillIcon: String {
        let provider = settings.provider
        guard provider.isLive else { return "sparkles" }
        return settings.isActiveProviderReady ? provider.iconName : "exclamationmark.triangle.fill"
    }

    private var providerPillTint: Color {
        let provider = settings.provider
        guard provider.isLive else { return JPTheme.accent }
        return settings.isActiveProviderReady ? JPTheme.accent : JPTheme.warning
    }

    private var providerPillHelp: String {
        let provider = settings.provider
        guard provider.isLive else {
            return "The built-in mock agent is answering. No network calls are made; switch providers in Settings → Providers."
        }
        if let issue = settings.activeProviderReadinessIssue {
            return "\(provider.displayName) needs setup: \(issue)"
        }
        return "\(provider.displayName) is answering with \(settings.activeModelDisplay). Requests go directly from this Mac; the key stays in the macOS Keychain."
    }

    private var statusText: String {
        if session.isLoading && session.messages.isEmpty {
            return "Loading conversation…"
        }
        switch session.runState {
        case .streaming:
            return "JobPilot is responding…"
        case .awaitingApproval:
            return "Waiting for your approval to continue"
        case .failed:
            return "The last run needs attention"
        case .cancelled:
            return "The last response was stopped"
        case .idle, .completed:
            return "Local-first workspace · Sensitive tools need approval"
        }
    }

    private var statusTint: Color {
        if session.isLoading && session.messages.isEmpty { return JPTheme.secondaryText }
        switch session.runState {
        case .streaming: return JPTheme.accent
        case .awaitingApproval: return JPTheme.warning
        case .failed: return JPTheme.danger
        case .cancelled: return JPTheme.secondaryText
        case .idle, .completed: return JPTheme.success
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if session.isLoading && session.messages.isEmpty {
            loadingState
        } else if let loadError = session.loadError, session.messages.isEmpty {
            loadErrorState(loadError)
        } else if session.messages.isEmpty {
            conversationEmptyState
        } else {
            MessagesScrollView(session: session)
        }
    }

    private var loadingState: some View {
        VStack(spacing: 10) {
            ProgressView()
                .progressViewStyle(.circular)
                .scaleEffect(0.8)
            Text("Loading conversation…")
                .font(.system(size: 12))
                .foregroundColor(JPTheme.secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loadErrorState(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 26))
                .foregroundColor(JPTheme.warning)
            Text("Couldn't open this conversation")
                .font(.system(size: 16, weight: .semibold))
            Text(message)
                .font(.system(size: 12))
                .foregroundColor(JPTheme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("Try again") {
                Task { await session.reload() }
            }
            .buttonStyle(.borderedProminent)
            .tint(JPTheme.accent)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var conversationEmptyState: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 16)
            BrandMark(size: 46)
            VStack(spacing: 6) {
                Text("What are you working on?")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                Text(emptyStateSubtitle)
                    .font(.system(size: 13))
                    .foregroundColor(JPTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .frame(maxWidth: 470)
            }

            VStack(spacing: 8) {
                if settings.provider == .mock {
                    suggestionButton(
                        prompt: "Help me plan my job search",
                        title: "Help me plan my job search",
                        subtitle: "Normal streaming reply",
                        icon: "sparkles"
                    )
                    suggestionButton(
                        prompt: "/tool preview a sensitive tool",
                        title: "/tool — preview an approval",
                        subtitle: "Review a simulated high-risk file write",
                        icon: "checkmark.shield"
                    )
                    suggestionButton(
                        prompt: "/fail recover from an error",
                        title: "/fail — preview error recovery",
                        subtitle: "See partial output, an inline error and Retry",
                        icon: "exclamationmark.triangle"
                    )
                } else {
                    suggestionButton(
                        prompt: "Help me plan my job search",
                        title: "Help me plan my job search",
                        subtitle: "Roles, positioning and next steps",
                        icon: "sparkles"
                    )
                    suggestionButton(
                        prompt: "Tailor my resume to a job description",
                        title: "Tailor my resume to a job description",
                        subtitle: "Paste the role and I'll suggest sharper bullets",
                        icon: "doc.text"
                    )
                    suggestionButton(
                        prompt: "Draft a follow-up after an interview",
                        title: "Draft a follow-up after an interview",
                        subtitle: "A short, specific thank-you note",
                        icon: "paperplane"
                    )
                }
            }
            .frame(maxWidth: 460)
            .padding(.top, 4)

            Text("Click a prompt to place it in the composer, then press ⌘↩.")
                .font(.system(size: 11))
                .foregroundColor(JPTheme.tertiaryText)

            Spacer(minLength: 16)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyStateSubtitle: String {
        let provider = settings.provider
        guard provider.isLive else {
            return "Send a message to start. The local mock agent streams replies, supports Stop and Retry, and pauses for your approval before sensitive tools."
        }
        if settings.isActiveProviderReady {
            return "Send a message to chat with \(settings.activeModelDisplay) on \(provider.displayName). Replies stream directly from this Mac, with Stop and Retry whenever you need them."
        }
        return "\(provider.displayName) is selected, but it still needs setup before it can reply. Open Settings → Providers to add a model, key or base URL."
    }

    private func suggestionButton(prompt: String, title: String, subtitle: String, icon: String) -> some View {
        Button {
            session.draft = prompt
            model.composerFocusRequest = UUID()
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(JPTheme.accent.opacity(0.10))
                        .frame(width: 30, height: 30)
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(JPTheme.accent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.primary)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundColor(JPTheme.secondaryText)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(JPTheme.tertiaryText)
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(JPTheme.hairline, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func persistenceNoticeBar(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundColor(JPTheme.warning)
            Text(text)
                .font(.system(size: 11))
                .foregroundColor(JPTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                session.persistenceNotice = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(JPTheme.secondaryText)
                    .padding(3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss notice")
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(JPTheme.warning.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(JPTheme.warning.opacity(0.25), lineWidth: 1)
        )
        .padding(.horizontal, 24)
        .padding(.bottom, 6)
    }
}

// MARK: - Scrolling transcript

private struct BottomOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct MessagesScrollView: View {
    @ObservedObject var session: ChatSession
    @State private var isNearBottom = true

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(session.messages) { message in
                            MessageRowView(
                                message: message,
                                session: session,
                                canRetry: message.id == session.messages.last?.id && session.canRetryLast
                            )
                            .id(message.id)
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("bottom")
                            .background(
                                GeometryReader { bottomProxy in
                                    Color.clear.preference(
                                        key: BottomOffsetKey.self,
                                        value: bottomProxy.frame(in: .named("chatScroll")).maxY
                                    )
                                }
                            )
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 24)
                    .frame(maxWidth: 840, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .coordinateSpace(name: "chatScroll")
                .onPreferenceChange(BottomOffsetKey.self) { maxY in
                    DispatchQueue.main.async {
                        isNearBottom = maxY <= geometry.size.height + 80
                    }
                }
                .onAppear {
                    scrollToBottom(proxy, animated: false)
                }
                .onChange(of: session.isLoading) { loading in
                    if !loading {
                        scrollToBottom(proxy, animated: false)
                    }
                }
                .onChange(of: session.messages.count) { _ in
                    let lastIsUser = session.messages.last?.role == .user
                    scrollToBottom(proxy, animated: true, force: lastIsUser)
                }
                .onChange(of: session.messages.last?.text) { _ in
                    scrollToBottom(proxy, animated: false)
                }
                .onChange(of: session.runState) { state in
                    if state == .awaitingApproval {
                        scrollToBottom(proxy, animated: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool, force: Bool = false) {
        guard force || isNearBottom else { return }
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            } else {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }
}
