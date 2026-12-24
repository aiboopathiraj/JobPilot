import Foundation
import Combine

/// App-wide state: the conversation list, current selection and a cache of
/// `ChatSession` objects so background runs survive switching conversations.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var conversations: [Conversation] = []
    @Published private(set) var selectedConversationID: UUID?
    @Published private(set) var selectedSession: ChatSession?
    @Published private(set) var isBootstrapped = false
    @Published var bannerMessage: String?
    @Published var composerFocusRequest = UUID()

    let config: AppConfig
    let settings: SettingsStore

    private let store: ConversationStore
    private let chatService: ChatService
    private var sessionCache: [UUID: ChatSession] = [:]
    private var bootstrapStarted = false

    init(
        store: ConversationStore,
        chatService: ChatService,
        settings: SettingsStore,
        config: AppConfig,
        startupNotice: String? = nil
    ) {
        self.store = store
        self.chatService = chatService
        self.settings = settings
        self.config = config
        self.bannerMessage = startupNotice
    }

    // MARK: - Startup

    func bootstrap() async {
        guard !bootstrapStarted else { return }
        bootstrapStarted = true

        do {
            try await store.markStreamingMessagesInterrupted()
            conversations = try await store.fetchAllConversations()
        } catch {
            bannerMessage = "Could not load local conversations. \(error.localizedDescription)"
            conversations = []
        }

        isBootstrapped = true
        guard !conversations.isEmpty else {
            selectedConversationID = nil
            selectedSession = nil
            return
        }

        let restoredID = settings.selectedConversationID
        let targetID = restoredID.flatMap { id in
            conversations.first(where: { $0.id == id })?.id
        } ?? conversations[0].id
        await activateConversation(id: targetID)
    }

    // MARK: - Conversation list

    func filteredConversations(matching query: String) -> [Conversation] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return conversations }
        return conversations.filter { $0.title.localizedCaseInsensitiveContains(trimmed) }
    }

    func title(for conversationID: UUID) -> String {
        conversations.first(where: { $0.id == conversationID })?.title ?? "Conversation"
    }

    func dismissBanner() {
        bannerMessage = nil
    }

    // MARK: - Selection

    /// Synchronous selection used by the sidebar binding. The newly shown
    /// `ChatView` calls `loadIfNeeded()` from its `.task`.
    func selectConversation(_ id: UUID) {
        guard conversations.contains(where: { $0.id == id }) else { return }
        if selectedConversationID == id, selectedSession != nil { return }

        selectedConversationID = id
        settings.selectedConversationID = id
        selectedSession = session(for: id)
    }

    private func activateConversation(id: UUID) async {
        guard let conversation = conversations.first(where: { $0.id == id }) else { return }
        selectedConversationID = conversation.id
        settings.selectedConversationID = conversation.id
        let session = self.session(for: conversation.id)
        selectedSession = session
        await session.loadIfNeeded()
    }

    private func session(for conversationID: UUID) -> ChatSession {
        if let cached = sessionCache[conversationID] {
            return cached
        }
        let session = ChatSession(conversationID: conversationID, chatService: chatService, store: store)
        session.onConversationActivity = { [weak self] prompt in
            await self?.handleConversationActivity(id: conversationID, prompt: prompt)
        }
        sessionCache[conversationID] = session
        return session
    }

    // MARK: - Create, rename, delete

    /// Creates a new conversation, or focuses the current one when it is still
    /// an untouched "New Chat".
    func createConversation() async {
        if let selectedID = selectedConversationID,
           let current = conversations.first(where: { $0.id == selectedID }),
           !current.isManuallyTitled,
           current.title == "New Chat",
           let session = sessionCache[selectedID],
           session.messages.isEmpty,
           !session.isLoading,
           session.loadError == nil,
           !session.isRunActive {
            selectedSession = session
            composerFocusRequest = UUID()
            return
        }

        let conversation = Conversation()
        do {
            try await store.upsert(conversation)
        } catch {
            bannerMessage = "Could not create a conversation. \(error.localizedDescription)"
            return
        }

        conversations.insert(conversation, at: 0)
        resortConversations()
        await activateConversation(id: conversation.id)
        composerFocusRequest = UUID()
    }

    func renameConversation(id: UUID, title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = conversations.firstIndex(where: { $0.id == id }) else { return }

        let previous = conversations[index]
        var updated = previous
        updated.title = trimmed
        updated.isManuallyTitled = true
        guard updated != previous else { return }

        conversations[index] = updated
        do {
            try await store.upsert(updated)
        } catch {
            if let rollbackIndex = conversations.firstIndex(where: { $0.id == id }) {
                conversations[rollbackIndex] = previous
            }
            bannerMessage = "Could not rename the conversation. \(error.localizedDescription)"
        }
    }

    func deleteConversation(id: UUID) async {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }

        let nextID: UUID?
        if conversations.indices.contains(index + 1) {
            nextID = conversations[index + 1].id
        } else if index > 0 {
            nextID = conversations[index - 1].id
        } else {
            nextID = nil
        }

        let cachedSession = sessionCache[id]
        cachedSession?.prepareForDeletion()
        sessionCache.removeValue(forKey: id)

        do {
            try await store.deleteConversation(id: id)
        } catch {
            bannerMessage = "Could not delete the conversation. \(error.localizedDescription)"
            // The cached session was discarded optimistically; rebuild it if
            // it is still on screen so the UI keeps working.
            if selectedConversationID == id {
                let replacement = session(for: id)
                selectedSession = replacement
                await replacement.loadIfNeeded()
            }
            return
        }

        conversations.removeAll { $0.id == id }

        if selectedConversationID == id {
            selectedConversationID = nil
            selectedSession = nil
            if let nextID = nextID {
                await activateConversation(id: nextID)
            } else {
                settings.selectedConversationID = nil
            }
        }
    }

    // MARK: - Activity and auto-title

    private func handleConversationActivity(id: UUID, prompt: String?) async {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }

        var updated = conversations[index]
        if let prompt = prompt, !updated.isManuallyTitled, updated.title == "New Chat" {
            updated.title = Self.autoTitle(from: prompt)
        }
        updated.updatedAt = Date()
        conversations[index] = updated
        resortConversations()

        do {
            try await store.upsert(updated)
        } catch {
            bannerMessage = "Could not save the conversation update. \(error.localizedDescription)"
        }
    }

    private func resortConversations() {
        // Reassigning the array guarantees a single published change.
        conversations = conversations.sorted(by: Self.sortConversations)
    }

    nonisolated private static func sortConversations(_ lhs: Conversation, _ rhs: Conversation) -> Bool {
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    static func autoTitle(from prompt: String) -> String {
        let words = prompt.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let joined = words.prefix(6).joined(separator: " ")
        guard !joined.isEmpty else { return "New Chat" }
        if joined.count > 48 {
            return String(joined.prefix(47)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return joined
    }
}
