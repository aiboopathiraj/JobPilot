import Foundation

/// Deterministic, local-only agent used in mock mode.
///
/// Supported development scenarios:
/// - normal text: streams a short planning reply
/// - `/tool`: asks for approval before a simulated high-risk `filesystem.write`
/// - `/fail`: streams a partial reply and then emits `runFailed`
actor MockChatService: ChatService {
    private enum ScriptOutcome {
        case completed
        case failed(message: String)
    }

    private let chunkDelayNanoseconds: UInt64
    private var activeApprovals: Set<UUID> = []
    private var approvalDecisions: [UUID: ApprovalDecision] = [:]

    init(chunkDelayNanoseconds: UInt64) {
        self.chunkDelayNanoseconds = chunkDelayNanoseconds
    }

    init(config: AppConfig) {
        self.init(chunkDelayNanoseconds: config.mockChunkDelayNanoseconds)
    }

    // MARK: - ChatService

    nonisolated func streamReply(for request: ChatRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.run(request: request, continuation: continuation)
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    func respondToApproval(id: UUID, decision: ApprovalDecision) async throws {
        guard activeApprovals.contains(id) else {
            throw ChatServiceError.unknownOrFinishedApproval
        }
        approvalDecisions[id] = decision
    }

    // MARK: - Script execution

    private func run(
        request: ChatRequest,
        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    ) async {
        defer { continuation.finish() }
        continuation.yield(.runStarted(runID: UUID()))

        do {
            let outcome = try await execute(request: request, continuation: continuation)
            guard !Task.isCancelled, let outcome = outcome else { return }
            switch outcome {
            case .completed:
                continuation.yield(.runCompleted)
            case .failed(let message):
                continuation.yield(.runFailed(message: message))
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            continuation.yield(.runFailed(message: error.localizedDescription))
        }
    }

    private func execute(
        request: ChatRequest,
        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    ) async throws -> ScriptOutcome? {
        let prompt = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)

        if prompt.hasPrefix("/tool") {
            return try await runToolDemo(continuation: continuation)
        }
        if prompt.hasPrefix("/fail") {
            return try await runFailureDemo(continuation: continuation)
        }
        return try await runNormalDemo(prompt: prompt, continuation: continuation)
    }

    private func runNormalDemo(
        prompt: String,
        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    ) async throws -> ScriptOutcome? {
        let preview = collapsedPreview(of: prompt, limit: 64)
        let reply = """
        Here's a mock planning reply for "\(preview)".

        I'm the offline mock agent, so no real LLM is connected in this mode. I can still demonstrate streaming, Stop, Retry, and approval-gated tools. Try "/tool" to review a simulated file write, or "/fail" to see error recovery. Switch to Gemini, OpenRouter, OpenCode or a custom provider in Settings → Providers for real replies.
        """
        try await streamText(reply, continuation: continuation)
        return Task.isCancelled ? nil : .completed
    }

    private func runFailureDemo(
        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    ) async throws -> ScriptOutcome? {
        try await streamText(
            "I started drafting a response, but this is the scripted failure scenario.",
            continuation: continuation
        )
        guard !Task.isCancelled else { return nil }
        if chunkDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: min(chunkDelayNanoseconds * 4, 160_000_000))
        }
        guard !Task.isCancelled else { return nil }
        return .failed(message: "Simulated failure from /fail. Your messages are safe — choose Retry to run it again.")
    }

    private func runToolDemo(
        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    ) async throws -> ScriptOutcome? {
        try await streamText(
            "I can save a short demo note for you, but writing files is a sensitive action. Please review the request below.",
            continuation: continuation
        )
        guard !Task.isCancelled else { return nil }

        let approvalID = UUID()
        let approval = ToolApprovalRequest(
            id: approvalID,
            toolName: "filesystem.write",
            argumentsJSON: "{\"path\":\"~/Documents/JobPilot-demo.txt\",\"content\":\"Hello from JobPilot\"}",
            risk: .high,
            summary: "Create a demo file in your Documents folder (simulated — no file is written)."
        )

        activeApprovals.insert(approvalID)
        approvalDecisions.removeValue(forKey: approvalID)
        defer {
            activeApprovals.remove(approvalID)
            approvalDecisions.removeValue(forKey: approvalID)
        }

        continuation.yield(.approvalRequested(approval))
        let decision = await waitForDecision(id: approvalID)
        guard let decision = decision, !Task.isCancelled else { return nil }

        continuation.yield(.approvalResolved(id: approvalID, decision: decision))

        if decision == .approve {
            continuation.yield(.toolStarted(id: approvalID, name: approval.toolName))
            if chunkDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: min(chunkDelayNanoseconds * 5, 200_000_000))
            }
            guard !Task.isCancelled else { return nil }
            continuation.yield(.toolFinished(id: approvalID, summary: "Simulated only — no file was written."))
            try await streamText(
                "Approved. The simulated write finished successfully; no real file was created in this mock build.",
                continuation: continuation
            )
        } else {
            try await streamText(
                "Understood — I did not run the tool and nothing was written. We can keep planning without touching any files.",
                continuation: continuation
            )
        }
        return Task.isCancelled ? nil : .completed
    }

    // MARK: - Helpers

    private func streamText(
        _ text: String,
        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    ) async throws {
        for chunk in Self.chunks(of: text) {
            try Task.checkCancellation()
            continuation.yield(.textDelta(chunk))
            if chunkDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: chunkDelayNanoseconds)
            }
        }
        try Task.checkCancellation()
    }

    private func waitForDecision(id: UUID) async -> ApprovalDecision? {
        let pollNanoseconds: UInt64 = 10_000_000
        while !Task.isCancelled {
            if let decision = approvalDecisions[id] {
                return decision
            }
            do {
                try await Task.sleep(nanoseconds: pollNanoseconds)
            } catch {
                return nil
            }
        }
        return nil
    }

    private func collapsedPreview(of text: String, limit: Int) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let cleaned = collapsed.isEmpty ? "your message" : collapsed
        if cleaned.count <= limit { return cleaned }
        return String(cleaned.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Splits text into small, readable chunks so streaming looks smooth even
    /// with a short delay per chunk.
    static func chunks(of text: String) -> [String] {
        var result: [String] = []
        var current = ""
        let breakCharacters: Set<Character> = [" ", "\n", ".", ",", "!", "?", ";", ":"]

        for character in text {
            current.append(character)
            if current.count >= 4, breakCharacters.contains(character) {
                result.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }
}
