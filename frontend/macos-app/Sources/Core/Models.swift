import Foundation

// MARK: - Conversation

struct Conversation: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var title: String
    var isManuallyTitled: Bool
    let createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        title: String = "New Chat",
        isManuallyTitled: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.isManuallyTitled = isManuallyTitled
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}

// MARK: - Messages

enum MessageRole: String, Codable, Sendable {
    case user
    case assistant
    case system
}

enum MessageStatus: String, Codable, Sendable {
    case sending
    case streaming
    case complete
    case cancelled
    case failed
    case interrupted
}

struct ChatMessage: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let conversationID: UUID
    var role: MessageRole
    var text: String
    var status: MessageStatus
    var errorMessage: String?
    var toolCalls: [ToolCall]
    let createdAt: Date
    var sequence: Int

    init(
        id: UUID = UUID(),
        conversationID: UUID,
        role: MessageRole,
        text: String = "",
        status: MessageStatus,
        errorMessage: String? = nil,
        toolCalls: [ToolCall] = [],
        createdAt: Date = Date(),
        sequence: Int
    ) {
        self.id = id
        self.conversationID = conversationID
        self.role = role
        self.text = text
        self.status = status
        self.errorMessage = errorMessage
        self.toolCalls = toolCalls
        self.createdAt = createdAt
        self.sequence = sequence
    }
}

// MARK: - Tool calls and approvals

enum ToolRisk: String, Codable, Sendable {
    case low
    case medium
    case high

    var displayName: String {
        switch self {
        case .low: return "LOW RISK"
        case .medium: return "MEDIUM RISK"
        case .high: return "HIGH RISK"
        }
    }
}

enum ToolCallStatus: String, Codable, Sendable {
    case pendingApproval
    case approved
    case denied
    case running
    case succeeded
    case failed
}

enum ApprovalDecision: String, Codable, Sendable {
    case approve
    case deny
}

struct ToolApprovalRequest: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let toolName: String
    let argumentsJSON: String
    let risk: ToolRisk
    let summary: String

    init(
        id: UUID = UUID(),
        toolName: String,
        argumentsJSON: String,
        risk: ToolRisk,
        summary: String
    ) {
        self.id = id
        self.toolName = toolName
        self.argumentsJSON = argumentsJSON
        self.risk = risk
        self.summary = summary
    }

    var toolCall: ToolCall {
        ToolCall(
            id: id,
            toolName: toolName,
            argumentsJSON: argumentsJSON,
            summary: summary,
            risk: risk,
            status: .pendingApproval,
            resultSummary: nil
        )
    }
}

struct ToolCall: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let toolName: String
    let argumentsJSON: String
    let summary: String
    let risk: ToolRisk
    var status: ToolCallStatus
    var resultSummary: String?
}

// MARK: - Agent events

struct ChatRequest: Sendable {
    let conversationID: UUID
    let prompt: String
    /// Completed messages that existed before the prompt being sent.
    let history: [ChatMessage]
}

enum AgentEvent: Sendable, Equatable {
    case runStarted(runID: UUID)
    case textDelta(String)
    /// A tool call was chosen by the model (used for automatic read-only tools
    /// that run without an approval prompt). Upserts the card in the message.
    case toolInvoked(ToolCall)
    case approvalRequested(ToolApprovalRequest)
    case approvalResolved(id: UUID, decision: ApprovalDecision)
    case toolStarted(id: UUID, name: String)
    case toolFinished(id: UUID, summary: String)
    case toolFailed(id: UUID, message: String)
    case runCompleted
    case runFailed(message: String)
}
