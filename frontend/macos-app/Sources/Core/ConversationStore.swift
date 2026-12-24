import Foundation

/// Persistence boundary for conversations, messages and tool-call state.
///
/// Phase 1 has two implementations: SQLite for the real app and an in-memory
/// store for tests plus the fallback when the database cannot be opened.
protocol ConversationStore: Sendable {
    func fetchAllConversations() async throws -> [Conversation]
    func upsert(_ conversation: Conversation) async throws
    func deleteConversation(id: UUID) async throws

    func fetchMessages(conversationID: UUID) async throws -> [ChatMessage]
    func upsert(_ message: ChatMessage) async throws

    /// Marks any message that was mid-stream when the app stopped as
    /// `interrupted`, and closes any pending tool calls.
    func markStreamingMessagesInterrupted() async throws
}

enum ConversationStoreError: LocalizedError, Equatable {
    case database(String)

    var errorDescription: String? {
        switch self {
        case .database(let message):
            return "Local database error: \(message)"
        }
    }
}
