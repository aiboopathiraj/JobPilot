import Foundation

@MainActor
private func makeTestSession(
    delayNanoseconds: UInt64 = 0
) async -> (session: ChatSession, store: InMemoryConversationStore, conversation: Conversation) {
    let store = InMemoryConversationStore()
    let conversation = Conversation()
    try! await store.upsert(conversation)
    let service = MockChatService(chunkDelayNanoseconds: delayNanoseconds)
    let session = ChatSession(conversationID: conversation.id, chatService: service, store: store)
    await session.loadIfNeeded()
    return (session, store, conversation)
}

@MainActor
func runChatSessionTests(_ runner: TestRunner) async {
    await runner.run("send streams a reply, persists both turns and reports activity") {
        let (session, store, conversation) = await makeTestSession()
        let recorder = ActivityRecorder()
        session.onConversationActivity = { prompt in
            await recorder.record(prompt)
        }

        await session.loadIfNeeded()
        runner.expectEqual(session.messages.count, 0)
        runner.expectEqual(session.runState, .idle)
        runner.expect(!session.canSend, "empty draft cannot be sent")

        session.draft = "   "
        runner.expect(!session.canSend, "whitespace-only draft cannot be sent")

        session.draft = "  Help me plan my job search  "
        runner.expect(session.canSend)
        session.send()

        runner.expectEqual(session.draft, "")
        runner.expectEqual(session.messages.count, 2)
        runner.expectEqual(session.messages[0].role, .user)
        runner.expectEqual(session.messages[0].text, "Help me plan my job search")
        runner.expectEqual(session.messages[0].status, .complete)
        runner.expectEqual(session.messages[0].sequence, 0)
        runner.expectEqual(session.messages[1].role, .assistant)
        runner.expectEqual(session.messages[1].status, .streaming)
        runner.expectEqual(session.messages[1].text, "")
        runner.expectEqual(session.messages[1].sequence, 1)
        runner.expectEqual(session.runState, .streaming)
        runner.expect(session.isRunActive)
        runner.expect(!session.canSend, "cannot send while a run is active")
        runner.expect(!session.canRetryLast, "cannot retry while a run is active")

        await session.waitForCurrentRun()

        runner.expectEqual(session.runState, .completed)
        runner.expect(!session.isRunActive)
        let assistant = session.messages[1]
        runner.expectEqual(assistant.status, .complete)
        runner.expect(assistant.text.contains("Help me plan my job search"))
        runner.expectNil(assistant.errorMessage)
        runner.expect(!session.canSend, "draft is empty after sending")

        let persisted = try await store.fetchMessages(conversationID: conversation.id)
        runner.expectEqual(persisted.count, 2)
        runner.expectEqual(persisted[0].id, session.messages[0].id)
        runner.expectEqual(persisted[1].id, assistant.id)
        runner.expectEqual(persisted[1].status, .complete)
        runner.expectEqual(persisted[1].text, assistant.text)

        let activity = await recorder.snapshot()
        runner.expectEqual(activity.count, 2)
        runner.expectEqual(activity.first ?? nil, "Help me plan my job search")
        runner.expect(activity.last! == nil, "terminal activity should not carry a prompt")
    }

    await runner.run("stop cancels a streaming reply and retry completes the same message") {
        let (session, store, conversation) = await makeTestSession(delayNanoseconds: 4_000_000)

        session.draft = "Tell me which roles fit my background"
        session.send()
        let sawPartial = await waitUntil { !(session.messages.last?.text.isEmpty ?? true) }
        runner.expect(sawPartial, "expected partial text before pressing Stop")

        session.stop()
        await session.waitForCurrentRun()

        runner.expectEqual(session.runState, .cancelled)
        let cancelled = session.messages[1]
        runner.expectEqual(cancelled.status, .cancelled)
        runner.expect(!cancelled.text.isEmpty, "partial text should be kept after Stop")
        runner.expect(cancelled.text.count < 400, "stopped reply should be partial, got \(cancelled.text.count) chars")
        runner.expect(session.canRetryLast)

        var persisted = try await store.fetchMessages(conversationID: conversation.id)
        runner.expectEqual(persisted.count, 2)
        runner.expectEqual(persisted[1].status, .cancelled)
        runner.expectEqual(persisted[1].text, cancelled.text)

        let cancelledID = cancelled.id
        session.retryLast()

        runner.expectEqual(session.runState, .streaming)
        runner.expectEqual(session.messages.count, 2)
        runner.expectEqual(session.messages[1].id, cancelledID)
        runner.expectEqual(session.messages[1].status, .streaming)
        runner.expectEqual(session.messages[1].text, "")

        await session.waitForCurrentRun()

        runner.expectEqual(session.runState, .completed)
        let retried = session.messages[1]
        runner.expectEqual(retried.id, cancelledID)
        runner.expectEqual(retried.status, .complete)
        runner.expect(retried.text.contains("Tell me which roles fit my background"))
        runner.expect(!session.canRetryLast, "completed reply cannot be retried")

        persisted = try await store.fetchMessages(conversationID: conversation.id)
        runner.expectEqual(persisted.count, 2)
        runner.expectEqual(persisted[1].id, cancelledID)
        runner.expectEqual(persisted[1].status, .complete)
        runner.expectEqual(persisted[1].text, retried.text)
    }

    await runner.run("/fail ends in failed state and retry reuses the same message id") {
        let (session, store, conversation) = await makeTestSession()

        session.draft = "/fail show the error state"
        session.send()
        await session.waitForCurrentRun()

        runner.expectEqual(session.runState, .failed)
        let failed = session.messages[1]
        runner.expectEqual(failed.status, .failed)
        runner.expect(failed.text.contains("scripted failure scenario"))
        runner.expect((failed.errorMessage ?? "").contains("Simulated failure"))
        runner.expect(session.canRetryLast)

        let persisted = try await store.fetchMessages(conversationID: conversation.id)
        runner.expectEqual(persisted.count, 2)
        runner.expectEqual(persisted[1].status, .failed)
        runner.expectEqual(persisted[1].text, failed.text)
        runner.expectEqual(persisted[1].errorMessage, failed.errorMessage)

        session.retryLast()
        runner.expectEqual(session.runState, .streaming)
        runner.expectEqual(session.messages.count, 2)
        runner.expectEqual(session.messages[1].id, failed.id)
        runner.expectEqual(session.messages[1].text, "")

        await session.waitForCurrentRun()

        runner.expectEqual(session.runState, .failed)
        runner.expectEqual(session.messages.count, 2)
        runner.expectEqual(session.messages[1].id, failed.id)
        runner.expectEqual(session.messages[1].status, .failed)
        runner.expect(session.canRetryLast)
    }

    await runner.run("/tool approve resolves the approval and persists the tool result") {
        let (session, store, conversation) = await makeTestSession()

        session.draft = "/tool write the demo file"
        session.send()
        let awaiting = await waitUntil { session.runState == .awaitingApproval }
        runner.expect(awaiting, "/tool should pause for approval")
        guard awaiting else { return }

        runner.expectEqual(session.messages.count, 2)
        let assistantID = session.messages[1].id
        runner.expect(session.messages[1].text.contains("sensitive action"))
        runner.expectEqual(session.messages[1].toolCalls.count, 1)
        let toolCall = session.messages[1].toolCalls[0]
        runner.expectEqual(toolCall.toolName, "filesystem.write")
        runner.expectEqual(toolCall.risk, .high)
        runner.expectEqual(toolCall.status, .pendingApproval)
        runner.expectEqual(session.pendingApprovalMessageID, assistantID)
        runner.expect(session.isRunActive)
        runner.expect(!session.canSend)
        runner.expectNil(session.approvalError)
        runner.expectNil(session.submittingApprovalID)

        // An unknown approval id surfaces an inline error without ending the run.
        await session.respondToApproval(id: UUID(), decision: .approve)
        runner.expect((session.approvalError ?? "").contains("no longer active"))
        runner.expectEqual(session.runState, .awaitingApproval)
        runner.expectNil(session.submittingApprovalID)

        await session.respondToApproval(id: toolCall.id, decision: .approve)
        await session.waitForCurrentRun()

        runner.expectEqual(session.runState, .completed)
        runner.expectNil(session.approvalError)
        runner.expectNil(session.submittingApprovalID)
        runner.expectNil(session.pendingApprovalMessageID)
        runner.expect(!session.isRunActive)
        let resolved = session.messages[1].toolCalls[0]
        runner.expectEqual(resolved.id, toolCall.id)
        runner.expectEqual(resolved.status, .succeeded)
        runner.expect((resolved.resultSummary ?? "").contains("Simulated only"))
        runner.expect(session.messages[1].text.contains("simulated write finished"))

        let persisted = try await store.fetchMessages(conversationID: conversation.id)
        runner.expectEqual(persisted.count, 2)
        runner.expectEqual(persisted[1].status, .complete)
        runner.expectEqual(persisted[1].toolCalls.count, 1)
        runner.expectEqual(persisted[1].toolCalls[0].id, toolCall.id)
        runner.expectEqual(persisted[1].toolCalls[0].status, .succeeded)
        runner.expectEqual(persisted[1].toolCalls[0].resultSummary, resolved.resultSummary)
        runner.expectEqual(persisted[1].text, session.messages[1].text)
    }

    await runner.run("/tool deny marks the tool denied and skips execution") {
        let (session, store, conversation) = await makeTestSession()

        session.draft = "/tool write the demo file"
        session.send()
        let awaiting = await waitUntil { session.runState == .awaitingApproval }
        runner.expect(awaiting, "/tool should pause for approval")
        guard awaiting, let toolCall = session.messages[1].toolCalls.first else {
            runner.expect(false, "missing tool call while awaiting approval")
            return
        }

        await session.respondToApproval(id: toolCall.id, decision: .deny)
        await session.waitForCurrentRun()

        runner.expectEqual(session.runState, .completed)
        let resolved = session.messages[1].toolCalls[0]
        runner.expectEqual(resolved.status, .denied)
        runner.expectNil(resolved.resultSummary)
        runner.expect(session.messages[1].text.contains("did not run the tool"))
        runner.expect(!session.messages[1].text.contains("simulated write finished"))
        runner.expectNil(session.approvalError)

        let persisted = try await store.fetchMessages(conversationID: conversation.id)
        runner.expectEqual(persisted.count, 2)
        runner.expectEqual(persisted[1].status, .complete)
        runner.expectEqual(persisted[1].toolCalls[0].status, .denied)
        runner.expectNil(persisted[1].toolCalls[0].resultSummary)
    }

    await runner.run("stop while awaiting approval fails the pending tool and allows retry") {
        let (session, store, conversation) = await makeTestSession()

        session.draft = "/tool write the demo file"
        session.send()
        let awaiting = await waitUntil { session.runState == .awaitingApproval }
        runner.expect(awaiting, "/tool should pause for approval")
        guard awaiting else { return }

        session.stop()
        await session.waitForCurrentRun()

        runner.expectEqual(session.runState, .cancelled)
        runner.expectEqual(session.messages[1].status, .cancelled)
        let toolCall = session.messages[1].toolCalls[0]
        runner.expectEqual(toolCall.status, .failed)
        runner.expectEqual(toolCall.resultSummary, "Cancelled before a decision.")
        runner.expectNil(session.pendingApprovalMessageID)
        runner.expect(session.canRetryLast)

        let persisted = try await store.fetchMessages(conversationID: conversation.id)
        runner.expectEqual(persisted.count, 2)
        runner.expectEqual(persisted[1].status, .cancelled)
        runner.expectEqual(persisted[1].toolCalls.count, 1)
        runner.expectEqual(persisted[1].toolCalls[0].status, .failed)
        runner.expectEqual(persisted[1].toolCalls[0].resultSummary, "Cancelled before a decision.")

        // Late approvals for the cancelled run must be rejected.
        await session.respondToApproval(id: toolCall.id, decision: .approve)
        runner.expectEqual(session.runState, .cancelled)
        runner.expectNil(session.approvalError)
    }

    await runner.run("loading an interrupted reply marks it failed and retry recovers") {
        let store = InMemoryConversationStore()
        let conversation = Conversation(title: "Interrupted chat", createdAt: Date(), updatedAt: Date())
        try await store.upsert(conversation)

        let user = ChatMessage(
            conversationID: conversation.id, role: .user, text: "Recover this prompt",
            status: .complete, sequence: 0
        )
        let originalTool = ToolCall(
            id: UUID(), toolName: "filesystem.write", argumentsJSON: "{}", summary: "Write",
            risk: .high, status: .pendingApproval, resultSummary: nil
        )
        let assistant = ChatMessage(
            conversationID: conversation.id, role: .assistant, text: "Partial answer",
            status: .streaming, toolCalls: [originalTool], sequence: 1
        )
        try await store.upsert(user)
        try await store.upsert(assistant)
        try await store.markStreamingMessagesInterrupted()

        let session = ChatSession(
            conversationID: conversation.id,
            chatService: MockChatService(chunkDelayNanoseconds: 0),
            store: store
        )
        await session.loadIfNeeded()

        runner.expectEqual(session.runState, .failed)
        runner.expectEqual(session.messages.count, 2)
        runner.expectEqual(session.messages[1].status, .interrupted)
        runner.expectEqual(session.messages[1].text, "Partial answer")
        runner.expectEqual(session.messages[1].toolCalls[0].status, .failed)
        runner.expect(session.canRetryLast)

        session.retryLast()
        await session.waitForCurrentRun()

        runner.expectEqual(session.runState, .completed)
        runner.expectEqual(session.messages.count, 2)
        runner.expectEqual(session.messages[1].id, assistant.id)
        runner.expectEqual(session.messages[1].status, .complete)
        runner.expectEqual(session.messages[1].toolCalls.count, 0)
        runner.expect(session.messages[1].text.contains("Recover this prompt"))

        let persisted = try await store.fetchMessages(conversationID: conversation.id)
        runner.expectEqual(persisted.count, 2)
        runner.expectEqual(persisted[1].status, .complete)
        runner.expectEqual(persisted[1].toolCalls.count, 0)
    }

    await runner.run("prepareForDeletion stops the run without further store writes") {
        let (session, store, conversation) = await makeTestSession(delayNanoseconds: 4_000_000)

        session.draft = "Delete me mid-run"
        session.send()
        let sawPartial = await waitUntil { !(session.messages.last?.text.isEmpty ?? true) }
        runner.expect(sawPartial, "expected partial text before deletion")

        session.prepareForDeletion()
        await session.waitForCurrentRun()

        let persisted = try await store.fetchMessages(conversationID: conversation.id)
        runner.expectEqual(persisted.count, 2)
        runner.expectEqual(persisted[1].status, .streaming)
        runner.expect(!session.canSend, "discarded session cannot send")
        runner.expect(!session.canRetryLast, "discarded session cannot retry")
        session.draft = "More text"
        runner.expect(!session.canSend, "discarded session cannot send even with a draft")
        session.send()
        runner.expectEqual(session.messages.count, 2)
    }

    await runner.run("send is ignored when a run is active or the draft is empty") {
        let (session, _, _) = await makeTestSession(delayNanoseconds: 2_000_000)

        session.send()
        runner.expectEqual(session.messages.count, 0)

        session.draft = "First prompt"
        session.send()
        runner.expectEqual(session.messages.count, 2)

        session.draft = "Second prompt"
        runner.expect(!session.canSend)
        session.send()
        runner.expectEqual(session.messages.count, 2)

        await session.waitForCurrentRun()
        runner.expectEqual(session.runState, .completed)
        runner.expectEqual(session.messages.count, 2)

        // The queued text is still in the composer and can now be sent.
        runner.expect(session.canSend)
        session.send()
        runner.expectEqual(session.messages.count, 4)
        runner.expectEqual(session.messages[2].text, "Second prompt")
        runner.expectEqual(session.messages[2].sequence, 2)
        runner.expectEqual(session.messages[3].sequence, 3)

        await session.waitForCurrentRun()
        runner.expectEqual(session.runState, .completed)
        runner.expect(session.messages[3].text.contains("Second prompt"))
    }
}
