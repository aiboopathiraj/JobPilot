import Foundation
import Combine

/// Owns the UI state and in-flight run for one conversation.
///
/// All mutations happen on the main actor. Persistence and streaming are awaited
/// inside one structured `Task` per run so Stop, Retry, terminal state and
/// database writes stay ordered. The session is retained by `AppModel`, which
/// is why switching conversations does not cancel an active stream.
@MainActor
final class ChatSession: ObservableObject, Identifiable {
    enum RunState: Equatable {
        case idle
        case streaming
        case awaitingApproval
        case completed
        case cancelled
        case failed
    }

    let conversationID: UUID
    nonisolated var id: UUID { conversationID }

    @Published private(set) var messages: [ChatMessage] = []
    @Published var draft: String = ""
    @Published private(set) var runState: RunState = .idle
    @Published private(set) var isLoading = false
    @Published private(set) var loadError: String?
    @Published private(set) var pendingApprovalMessageID: UUID?
    @Published private(set) var submittingApprovalID: UUID?
    @Published private(set) var approvalError: String?
    @Published var persistenceNotice: String?

    /// Called when a run starts or reaches a terminal state. The prompt is
    /// non-nil for a new user turn (used for auto-title) and nil otherwise.
    var onConversationActivity: ((String?) async -> Void)?

    private let chatService: ChatService
    private let store: ConversationStore
    private var hasLoaded = false
    private var streamTask: Task<Void, Never>?
    private var activeAssistantMessageID: UUID?
    private var isDiscarded = false

    init(conversationID: UUID, chatService: ChatService, store: ConversationStore) {
        self.conversationID = conversationID
        self.chatService = chatService
        self.store = store
    }

    // MARK: - Derived state

    var isRunActive: Bool {
        runState == .streaming || runState == .awaitingApproval
    }

    var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canSend: Bool {
        hasLoaded && !isLoading && !isRunActive && !isDiscarded && !trimmedDraft.isEmpty
    }

    var canRetryLast: Bool {
        guard hasLoaded, !isLoading, !isRunActive, !isDiscarded, let last = messages.last else { return false }
        guard last.role == .assistant else { return false }
        return last.status == .failed || last.status == .cancelled || last.status == .interrupted
    }

    // MARK: - Loading

    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading, !isDiscarded else { return }
        isLoading = true
        loadError = nil
        defer { isLoading = false }

        do {
            let fetched = try await store.fetchMessages(conversationID: conversationID)
            guard !isDiscarded else { return }
            messages = fetched
            hasLoaded = true
            runState = Self.runState(for: fetched.last)
        } catch {
            guard !isDiscarded else { return }
            loadError = "Could not load this conversation. \(error.localizedDescription)"
        }
    }

    func reload() async {
        guard !isRunActive else { return }
        hasLoaded = false
        await loadIfNeeded()
    }

    private static func runState(for lastMessage: ChatMessage?) -> RunState {
        guard let last = lastMessage, last.role == .assistant else { return .idle }
        switch last.status {
        case .complete: return .completed
        case .cancelled: return .cancelled
        case .failed, .interrupted, .sending, .streaming: return .failed
        }
    }

    // MARK: - Sending and retrying

    func send() {
        guard canSend else { return }
        let prompt = trimmedDraft
        draft = ""

        let history = messages.filter { $0.status == .complete }
        let nextSequence = (messages.map(\.sequence).max() ?? -1) + 1
        let now = Date()
        let userMessage = ChatMessage(
            conversationID: conversationID,
            role: .user,
            text: prompt,
            status: .complete,
            createdAt: now,
            sequence: nextSequence
        )
        let assistantMessage = ChatMessage(
            conversationID: conversationID,
            role: .assistant,
            text: "",
            status: .streaming,
            createdAt: now,
            sequence: nextSequence + 1
        )

        messages.append(userMessage)
        messages.append(assistantMessage)
        beginRun(assistantID: assistantMessage.id)
        let request = ChatRequest(conversationID: conversationID, prompt: prompt, history: history)

        streamTask = Task { [weak self] in
            guard let self = self else { return }
            await self.execute(
                request: request,
                newUserMessage: userMessage,
                assistantMessage: assistantMessage,
                restoredDraftOnSaveFailure: prompt
            )
        }
    }

    func retryLast() {
        guard canRetryLast,
              let failed = messages.last,
              failed.role == .assistant,
              let userIndex = messages.lastIndex(where: { $0.role == .user && $0.sequence < failed.sequence }) else {
            return
        }

        let userMessage = messages[userIndex]
        let history = messages.filter { $0.sequence < userMessage.sequence && $0.status == .complete }
        let placeholder = ChatMessage(
            id: failed.id,
            conversationID: conversationID,
            role: .assistant,
            text: "",
            status: .streaming,
            errorMessage: nil,
            toolCalls: [],
            createdAt: failed.createdAt,
            sequence: failed.sequence
        )

        messages[messages.count - 1] = placeholder
        beginRun(assistantID: placeholder.id)
        let request = ChatRequest(conversationID: conversationID, prompt: userMessage.text, history: history)

        streamTask = Task { [weak self] in
            guard let self = self else { return }
            await self.execute(
                request: request,
                newUserMessage: nil,
                assistantMessage: placeholder,
                restoredDraftOnSaveFailure: nil
            )
        }
    }

    private func beginRun(assistantID: UUID) {
        activeAssistantMessageID = assistantID
        runState = .streaming
        pendingApprovalMessageID = nil
        submittingApprovalID = nil
        approvalError = nil
        persistenceNotice = nil
    }

    // MARK: - Run lifecycle

    func stop() {
        guard isRunActive else { return }
        streamTask?.cancel()
    }

    func prepareForDeletion() {
        isDiscarded = true
        streamTask?.cancel()
        streamTask = nil
        activeAssistantMessageID = nil
    }

    func waitForCurrentRun() async {
        let task = streamTask
        await task?.value
    }

    func respondToApproval(id: UUID, decision: ApprovalDecision) async {
        guard runState == .awaitingApproval, submittingApprovalID == nil else { return }
        submittingApprovalID = id
        approvalError = nil
        do {
            try await chatService.respondToApproval(id: id, decision: decision)
            // Stay in the submitting state until `.approvalResolved` arrives.
        } catch {
            guard !isDiscarded, runState == .awaitingApproval, pendingApprovalMessageID != nil else { return }
            submittingApprovalID = nil
            approvalError = "Could not send your decision: \(error.localizedDescription)"
        }
    }

    private func execute(
        request: ChatRequest,
        newUserMessage: ChatMessage?,
        assistantMessage: ChatMessage,
        restoredDraftOnSaveFailure: String?
    ) async {
        let assistantID = assistantMessage.id

        // Let the sidebar update its title/order immediately, before I/O.
        if let newUserMessage = newUserMessage {
            await onConversationActivity?(newUserMessage.text)
        } else {
            await onConversationActivity?(nil)
        }
        if isDiscarded { return }

        do {
            if let newUserMessage = newUserMessage {
                try await store.upsert(newUserMessage)
            }
            try await store.upsert(assistantMessage)
        } catch {
            guard !isDiscarded else { return }
            await finalizeFailed(
                assistantID: assistantID,
                message: "Could not save this turn to the local database: \(error.localizedDescription)",
                restoredDraft: restoredDraftOnSaveFailure,
                persist: false
            )
            return
        }
        if isDiscarded { return }

        let stream = chatService.streamReply(for: request)
        do {
            for try await event in stream {
                if isDiscarded { return }
                if Task.isCancelled { break }
                guard activeAssistantMessageID == assistantID else { return }

                switch event {
                case .runStarted:
                    break

                case .textDelta(let delta):
                    updateMessage(assistantID) { message in
                        message.text += delta
                    }

                case .toolInvoked(let call):
                    updateMessage(assistantID) { message in
                        if let index = message.toolCalls.firstIndex(where: { $0.id == call.id }) {
                            message.toolCalls[index] = call
                        } else {
                            message.toolCalls.append(call)
                        }
                    }

                case .approvalRequested(let approval):
                    updateMessage(assistantID) { message in
                        if !message.toolCalls.contains(where: { $0.id == approval.id }) {
                            message.toolCalls.append(approval.toolCall)
                        }
                    }
                    pendingApprovalMessageID = assistantID
                    submittingApprovalID = nil
                    approvalError = nil
                    runState = .awaitingApproval

                case .approvalResolved(let id, let decision):
                    updateMessage(assistantID) { message in
                        guard let index = message.toolCalls.firstIndex(where: { $0.id == id }) else { return }
                        message.toolCalls[index].status = decision == .approve ? .approved : .denied
                    }
                    if submittingApprovalID == id {
                        submittingApprovalID = nil
                    }
                    if pendingApprovalMessageID == assistantID {
                        pendingApprovalMessageID = nil
                    }
                    approvalError = nil
                    runState = .streaming

                case .toolStarted(let id, _):
                    updateMessage(assistantID) { message in
                        guard let index = message.toolCalls.firstIndex(where: { $0.id == id }) else { return }
                        message.toolCalls[index].status = .running
                    }

                case .toolFinished(let id, let summary):
                    updateMessage(assistantID) { message in
                        guard let index = message.toolCalls.firstIndex(where: { $0.id == id }) else { return }
                        message.toolCalls[index].status = .succeeded
                        message.toolCalls[index].resultSummary = summary
                    }

                case .toolFailed(let id, let failureMessage):
                    updateMessage(assistantID) { message in
                        guard let index = message.toolCalls.firstIndex(where: { $0.id == id }) else { return }
                        message.toolCalls[index].status = .failed
                        message.toolCalls[index].resultSummary = failureMessage
                    }

                case .runCompleted:
                    await finalizeCompleted(assistantID: assistantID)
                    return

                case .runFailed(let message):
                    await finalizeFailed(assistantID: assistantID, message: message, restoredDraft: nil, persist: true)
                    return
                }
            }
        } catch {
            if isDiscarded { return }
            if Task.isCancelled || error is CancellationError {
                await finalizeCancelled(assistantID: assistantID)
            } else {
                await finalizeFailed(
                    assistantID: assistantID,
                    message: error.localizedDescription,
                    restoredDraft: nil,
                    persist: true
                )
            }
            return
        }

        guard !isDiscarded, activeAssistantMessageID == assistantID else { return }
        if Task.isCancelled {
            await finalizeCancelled(assistantID: assistantID)
        } else {
            await finalizeFailed(
                assistantID: assistantID,
                message: "The agent stream ended before the run completed. Choose Retry to try again.",
                restoredDraft: nil,
                persist: true
            )
        }
    }

    private func finalizeCompleted(assistantID: UUID) async {
        guard !isDiscarded, activeAssistantMessageID == assistantID else { return }
        updateMessage(assistantID) { message in
            message.status = .complete
            message.errorMessage = nil
        }
        let snapshot = messages.first(where: { $0.id == assistantID })
        clearRunTracking()
        runState = .completed

        await onConversationActivity?(nil)
        if let snapshot = snapshot {
            await persist(snapshot)
        }
    }

    private func finalizeFailed(
        assistantID: UUID,
        message: String,
        restoredDraft: String?,
        persist: Bool
    ) async {
        guard !isDiscarded, activeAssistantMessageID == assistantID else { return }
        if let restoredDraft = restoredDraft, draft.isEmpty {
            draft = restoredDraft
        }
        updateMessage(assistantID) { assistant in
            assistant.status = .failed
            assistant.errorMessage = message
        }
        let snapshot = messages.first(where: { $0.id == assistantID })
        clearRunTracking()
        runState = .failed

        await onConversationActivity?(nil)
        if persist, let snapshot = snapshot {
            await self.persist(snapshot)
        }
    }

    private func finalizeCancelled(assistantID: UUID) async {
        guard !isDiscarded, activeAssistantMessageID == assistantID else { return }
        updateMessage(assistantID) { message in
            message.status = .cancelled
            message.errorMessage = nil
            for index in message.toolCalls.indices {
                switch message.toolCalls[index].status {
                case .pendingApproval:
                    message.toolCalls[index].status = .failed
                    message.toolCalls[index].resultSummary = "Cancelled before a decision."
                case .approved, .running:
                    message.toolCalls[index].status = .failed
                    message.toolCalls[index].resultSummary = "Cancelled before completion."
                case .denied, .succeeded, .failed:
                    break
                }
            }
        }
        let snapshot = messages.first(where: { $0.id == assistantID })
        clearRunTracking()
        runState = .cancelled

        await onConversationActivity?(nil)
        if let snapshot = snapshot {
            await persist(snapshot)
        }
    }

    private func clearRunTracking() {
        activeAssistantMessageID = nil
        pendingApprovalMessageID = nil
        submittingApprovalID = nil
        approvalError = nil
        streamTask = nil
    }

    private func persist(_ message: ChatMessage) async {
        // A conversation can be deleted while a finalizer is between awaits;
        // never write a message back for a discarded session.
        guard !isDiscarded else { return }
        do {
            try await store.upsert(message)
        } catch {
            guard !isDiscarded else { return }
            persistenceNotice = "Could not save the latest message. \(error.localizedDescription)"
        }
    }

    private func updateMessage(_ id: UUID, _ mutate: (inout ChatMessage) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        var copy = messages[index]
        mutate(&copy)
        messages[index] = copy
    }
}
