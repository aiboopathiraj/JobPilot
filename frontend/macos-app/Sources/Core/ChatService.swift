import Foundation

/// The boundary between the Swift UI and whichever agent runtime is active.
///
/// `MockChatService` is the offline demo agent. `RoutedChatService` sends each
/// run either to that mock or to `LiveChatService`, which streams from an
/// OpenAI-compatible provider (Gemini, OpenRouter, OpenCode or custom BYOK).
/// `ChatSession` and the SwiftUI views never need to know which one answered.
protocol ChatService: Sendable {
    /// Starts a run and returns its event stream. Cancelling the consuming task
    /// or the stream's termination must stop the underlying work promptly.
    func streamReply(for request: ChatRequest) -> AsyncThrowingStream<AgentEvent, Error>

    /// Sends the user's explicit decision for a pending sensitive tool call.
    func respondToApproval(id: UUID, decision: ApprovalDecision) async throws
}

enum ChatServiceError: LocalizedError, Equatable {
    case unknownOrFinishedApproval

    var errorDescription: String? {
        switch self {
        case .unknownOrFinishedApproval:
            return "That approval request is no longer active."
        }
    }
}
