import Foundation

private func request(prompt: String) -> ChatRequest {
    ChatRequest(conversationID: UUID(), prompt: prompt, history: [])
}

private func collect(_ stream: AsyncThrowingStream<AgentEvent, Error>) async throws -> [AgentEvent] {
    var events: [AgentEvent] = []
    for try await event in stream {
        events.append(event)
    }
    return events
}

private func deltaText(_ events: [AgentEvent]) -> String {
    events.reduce(into: "") { text, event in
        if case .textDelta(let delta) = event {
            text += delta
        }
    }
}

@MainActor
func runMockChatServiceTests(_ runner: TestRunner) async {
    await runner.run("chunks(of:) reassembles the original text") {
        let samples = [
            "Hello world. This is JobPilot!",
            "",
            "No punctuation at all",
            "Line one\nLine two\n\nLine three",
            "unicode ✨ emoji 👋 and text"
        ]
        for sample in samples {
            runner.expectEqual(MockChatService.chunks(of: sample).joined(), sample)
        }
    }

    await runner.run("normal prompt streams deltas and completes") {
        let service = MockChatService(chunkDelayNanoseconds: 0)
        let events = try await collect(service.streamReply(for: request(prompt: "Help me plan my job search")))

        guard case .runStarted = events.first else {
            runner.expect(false, "first event should be runStarted, got \(String(describing: events.first))")
            return
        }
        runner.expectEqual(events.last, .runCompleted)

        let text = deltaText(events)
        runner.expect(text.contains("mock planning reply"))
        runner.expect(text.contains("Help me plan my job search"))
        runner.expect(text.contains("/tool"))
        runner.expect(text.contains("/fail"))

        let hasApproval = events.contains {
            if case .approvalRequested = $0 { return true }
            return false
        }
        runner.expect(!hasApproval, "normal prompt must not request approval")
        runner.expect(deltaText(events).count > 40, "reply should be split into several chunks")
    }

    await runner.run("normal prompt collapses whitespace in the preview") {
        let service = MockChatService(chunkDelayNanoseconds: 0)
        let events = try await collect(service.streamReply(for: request(prompt: "   plan\n\n my\tweek   ")))
        let text = deltaText(events)
        runner.expect(text.contains("plan my week"))
        runner.expect(!text.contains("plan\n\n my"))
    }

    await runner.run("/fail streams partial text and then fails") {
        let service = MockChatService(chunkDelayNanoseconds: 0)
        let events = try await collect(service.streamReply(for: request(prompt: "/fail please")))

        let text = deltaText(events)
        runner.expect(text.contains("scripted failure scenario"))
        runner.expect(!events.contains(.runCompleted))

        guard case .runFailed(let message)? = events.last else {
            runner.expect(false, "last event should be runFailed, got \(String(describing: events.last))")
            return
        }
        runner.expect(message.contains("Simulated failure"))
        runner.expect(message.contains("Retry"))
    }

    await runner.run("/tool approve emits approval, tool lifecycle and completion") {
        let service = MockChatService(chunkDelayNanoseconds: 0)
        let stream = service.streamReply(for: request(prompt: "/tool write a demo file"))

        var events: [AgentEvent] = []
        var approvalID: UUID?
        for try await event in stream {
            events.append(event)
            if case .approvalRequested(let approval) = event {
                approvalID = approval.id
                runner.expectEqual(approval.toolName, "filesystem.write")
                runner.expectEqual(approval.risk, .high)
                runner.expectEqual(approval.argumentsJSON, "{\"path\":\"~/Documents/JobPilot-demo.txt\",\"content\":\"Hello from JobPilot\"}")
                runner.expectEqual(approval.toolCall.status, .pendingApproval)
                try await service.respondToApproval(id: approval.id, decision: .approve)
            }
        }

        guard let id = approvalID else {
            runner.expect(false, "expected an approval request")
            return
        }

        runner.expectEqual(events.last, .runCompleted)
        runner.expect(events.contains(.approvalResolved(id: id, decision: .approve)), "missing approvalResolved approve")
        runner.expect(events.contains(.toolStarted(id: id, name: "filesystem.write")), "missing toolStarted")
        runner.expect(events.contains(.toolFinished(id: id, summary: "Simulated only — no file was written.")), "missing toolFinished")

        let resolvedIndex = events.firstIndex(of: .approvalResolved(id: id, decision: .approve)) ?? -1
        let requestedIndex = events.firstIndex {
            if case .approvalRequested(let approval) = $0 { return approval.id == id }
            return false
        } ?? -1
        runner.expect(requestedIndex >= 0 && resolvedIndex > requestedIndex, "approval must resolve after it is requested")

        let text = deltaText(events)
        runner.expect(text.contains("sensitive action"))
        runner.expect(text.contains("simulated write finished"))
    }

    await runner.run("/tool deny skips the tool and completes") {
        let service = MockChatService(chunkDelayNanoseconds: 0)
        let stream = service.streamReply(for: request(prompt: "/tool write a demo file"))

        var events: [AgentEvent] = []
        var approvalID: UUID?
        for try await event in stream {
            events.append(event)
            if case .approvalRequested(let approval) = event {
                approvalID = approval.id
                try await service.respondToApproval(id: approval.id, decision: .deny)
            }
        }

        guard let id = approvalID else {
            runner.expect(false, "expected an approval request")
            return
        }

        runner.expectEqual(events.last, .runCompleted)
        runner.expect(events.contains(.approvalResolved(id: id, decision: .deny)), "missing approvalResolved deny")
        runner.expect(!events.contains(.toolStarted(id: id, name: "filesystem.write")), "denied tool must not start")
        runner.expect(!events.contains(.toolFinished(id: id, summary: "Simulated only — no file was written.")), "denied tool must not finish")

        let text = deltaText(events)
        runner.expect(text.contains("did not run the tool"))
        runner.expect(!text.contains("simulated write finished"))
    }

    await runner.run("unknown approval id throws a typed error") {
        let service = MockChatService(chunkDelayNanoseconds: 0)
        do {
            try await service.respondToApproval(id: UUID(), decision: .approve)
            runner.expect(false, "responding to an unknown approval should throw")
        } catch let error as ChatServiceError {
            runner.expectEqual(error, .unknownOrFinishedApproval)
        } catch {
            runner.expect(false, "unexpected error type: \(error)")
        }
    }

    await runner.run("cancelling a consumer stops the run and releases the pending approval") {
        let service = MockChatService(chunkDelayNanoseconds: 0)
        let stream = service.streamReply(for: request(prompt: "/tool pending approval"))
        let consumer = Task { () -> UUID? in
            var approvalID: UUID?
            do {
                for try await event in stream {
                    if case .approvalRequested(let approval) = event {
                        approvalID = approval.id
                    }
                }
            } catch {
                // Cancellation is expected here.
            }
            return approvalID
        }

        // Let the scripted text drain and the approval request arrive.
        try? await Task.sleep(nanoseconds: 120_000_000)
        consumer.cancel()
        let approvalID = await consumer.value

        guard let id = approvalID else {
            runner.expect(false, "expected the approval request before cancellation")
            return
        }

        // The producer task is cancelled through the stream's termination
        // handler; give it a moment to unwind and release the approval.
        try? await Task.sleep(nanoseconds: 80_000_000)
        var released = false
        do {
            try await service.respondToApproval(id: id, decision: .approve)
        } catch {
            released = true
        }
        runner.expect(released, "cancelled run should release its pending approval")
    }

    await runner.run("cancelling a normal stream stops before completion") {
        let service = MockChatService(chunkDelayNanoseconds: 4_000_000)
        let stream = service.streamReply(for: request(prompt: "Help me plan my job search carefully"))
        let consumer = Task { () -> [AgentEvent] in
            var events: [AgentEvent] = []
            do {
                for try await event in stream {
                    events.append(event)
                }
            } catch {
                // Cancellation is expected here.
            }
            return events
        }

        try? await Task.sleep(nanoseconds: 30_000_000)
        consumer.cancel()
        let events = await consumer.value

        runner.expect(!events.contains(.runCompleted), "cancelled stream must not emit runCompleted")
        let text = deltaText(events)
        runner.expect(text.count < 400, "cancelled stream should stop early, got \(text.count) characters")
    }
}
