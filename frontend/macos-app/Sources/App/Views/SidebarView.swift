import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: SettingsStore

    @State private var searchText = ""
    @State private var conversationToRename: Conversation?
    @State private var conversationToDelete: Conversation?

    private var filteredConversations: [Conversation] {
        model.filteredConversations(matching: searchText)
    }

    private var selectionBinding: Binding<UUID?> {
        Binding(
            get: { model.selectedConversationID },
            set: { newValue in
                if let id = newValue {
                    model.selectConversation(id)
                }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            brandHeader
            newConversationButton
            searchField

            if let banner = model.bannerMessage {
                bannerView(banner)
            }

            conversationList
            Divider()
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 250, idealWidth: 272, maxWidth: 330)
        .sheet(item: $conversationToRename) { conversation in
            RenameConversationSheet(conversation: conversation) { newTitle in
                Task {
                    await model.renameConversation(id: conversation.id, title: newTitle)
                }
            }
        }
        .alert(item: $conversationToDelete) { conversation in
            Alert(
                title: Text("Delete conversation?"),
                message: Text("\"\(conversation.title)\" and its messages will be removed from this Mac. This can't be undone."),
                primaryButton: .destructive(Text("Delete")) {
                    Task { await model.deleteConversation(id: conversation.id) }
                },
                secondaryButton: .cancel()
            )
        }
    }

    // MARK: - Header

    private var brandHeader: some View {
        HStack(spacing: 10) {
            BrandMark(size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text("JobPilot")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                Text("Local-first job copilot")
                    .font(.system(size: 11))
                    .foregroundColor(JPTheme.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private var newConversationButton: some View {
        Button {
            Task { await model.createConversation() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .bold))
                Text("New conversation")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                Text("⌘N")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.75))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(JPTheme.accentGradient)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .help("Start a new conversation (⌘N)")
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(JPTheme.secondaryText)
            TextField("Search conversations", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(JPTheme.tertiaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .help("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(JPTheme.hairline, lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.top, 12)
    }

    private func bannerView(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundColor(JPTheme.warning)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11))
                .foregroundColor(JPTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                model.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(JPTheme.secondaryText)
                    .padding(3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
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
        .padding(.horizontal, 14)
        .padding(.top, 10)
    }

    // MARK: - Conversations

    @ViewBuilder
    private var conversationList: some View {
        if filteredConversations.isEmpty {
            VStack(spacing: 8) {
                Spacer(minLength: 12)
                Image(systemName: searchText.isEmpty ? "tray" : "magnifyingglass")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundColor(JPTheme.tertiaryText)
                Text(searchText.isEmpty ? "No conversations yet" : "No matches")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(JPTheme.secondaryText)
                Text(searchText.isEmpty ? "Start a new conversation to plan your next role." : "Try a different title.")
                    .font(.system(size: 11))
                    .foregroundColor(JPTheme.tertiaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 22)
                Spacer(minLength: 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: selectionBinding) {
                Section(
                    header: Text(searchText.isEmpty ? "RECENT" : "MATCHES")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(JPTheme.tertiaryText)
                ) {
                    ForEach(filteredConversations) { conversation in
                        ConversationRowView(
                            conversation: conversation,
                            onRename: { conversationToRename = conversation },
                            onDelete: { requestDelete(conversation) }
                        )
                            .tag(conversation.id)
                            .contextMenu {
                                Button("Rename…") {
                                    conversationToRename = conversation
                                }
                                Divider()
                                Button("Delete…") {
                                    requestDelete(conversation)
                                }
                            }
                    }
                }
            }
            .listStyle(.sidebar)
            .padding(.top, 6)
            .onDeleteCommand {
                if let selectedID = model.selectedConversationID,
                   let selected = filteredConversations.first(where: { $0.id == selectedID }) {
                    requestDelete(selected)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(footerTint)
                    .frame(width: 6, height: 6)
                Text(footerLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(JPTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .help(footerHelp)

            Spacer(minLength: 0)

            Button {
                JPMacOS.openSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(JPTheme.secondaryText)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
            .help("Settings (⌘,)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private var footerLabel: String {
        let provider = settings.provider
        guard provider.isLive else { return "Mock mode" }
        guard settings.isActiveProviderReady else { return "\(provider.shortName) · setup needed" }
        return "\(provider.shortName) · \(settings.activeModelDisplay)"
    }

    private var footerTint: Color {
        let provider = settings.provider
        guard provider.isLive else { return JPTheme.success }
        return settings.isActiveProviderReady ? JPTheme.accent : JPTheme.warning
    }

    private var footerHelp: String {
        let provider = settings.provider
        guard provider.isLive else {
            return "Mock mode is active. Replies are generated locally; switch providers in Settings → Providers."
        }
        if let issue = settings.activeProviderReadinessIssue {
            return "\(provider.displayName) needs setup: \(issue)"
        }
        return "\(provider.displayName) · \(settings.activeModelDisplay). API keys stay in the macOS Keychain. Change this in Settings → Providers."
    }

    private func requestDelete(_ conversation: Conversation) {
        if settings.confirmBeforeDelete {
            conversationToDelete = conversation
        } else {
            Task { await model.deleteConversation(id: conversation.id) }
        }
    }
}
