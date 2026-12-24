import Foundation

/// In-memory reference implementation of `ConversationStore`.
/// Used by tests and as a safe fallback if SQLite cannot be opened.
actor InMemoryConversationStore: ConversationStore {
    private var conversationsByID: [UUID: Conversation] = [:]
    private var messagesByID: [UUID: ChatMessage] = [:]

    init(conversations: [Conversation] = [], messages: [ChatMessage] = []) {
        for conversation in conversations {
            conversationsByID[conversation.id] = conversation
        }
        for message in messages {
            messagesByID[message.id] = message
        }
    }

    func fetchAllConversations() async throws -> [Conversation] {
        conversationsByID.values.sorted(by: Self.sortConversations)
    }

    func upsert(_ conversation: Conversation) async throws {
        conversationsByID[conversation.id] = conversation
    }

    func deleteConversation(id: UUID) async throws {
        conversationsByID.removeValue(forKey: id)
        messagesByID = messagesByID.filter { $0.value.conversationID != id }
    }

    func fetchMessages(conversationID: UUID) async throws -> [ChatMessage] {
        messagesByID.values
            .filter { $0.conversationID == conversationID }
            .sorted { lhs, rhs in
                if lhs.sequence != rhs.sequence { return lhs.sequence < rhs.sequence }
                return lhs.createdAt < rhs.createdAt
            }
    }

    func upsert(_ message: ChatMessage) async throws {
        messagesByID[message.id] = message
    }

    func markStreamingMessagesInterrupted() async throws {
        for (id, var message) in messagesByID where message.status == .sending || message.status == .streaming {
            message.status = .interrupted
            for index in message.toolCalls.indices {
                let status = message.toolCalls[index].status
                if status == .pendingApproval || status == .approved || status == .running {
                    message.toolCalls[index].status = .failed
                    message.toolCalls[index].resultSummary = "Interrupted before this tool finished."
                }
            }
            messagesByID[id] = message
        }
    }

    private static func sortConversations(_ lhs: Conversation, _ rhs: Conversation) -> Bool {
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
