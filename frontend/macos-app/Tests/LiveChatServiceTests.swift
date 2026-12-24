import Foundation

// MARK: - URLProtocol stub

/// In-process transport double for `LiveChatService` tests. It never touches
/// the network: each test installs a canned response, and the stub records the
/// requests it receives. Supports delayed chunks so streaming and cancellation
/// can be observed end to end through `URLSession.bytes(for:)`.
final class StubURLProtocol: URLProtocol {
    struct Stub {
        var statusCode: Int = 200
        var headers: [String: String] = ["Content-Type": "text/event-stream; charset=utf-8"]
        var error: Error?
        var chunks: [(delay: TimeInterval, data: Data)] = []
    }

    struct Recorded {
        let request: URLRequest
        let body: Data?
    }

    private static let stateLock = NSLock()
    private static var stub: Stub?
    private static var queued: [Stub] = []
    private static var recorded: [Recorded] = []
    private static var stoppedCount = 0

    static func install(_ stub: Stub) {
        stateLock.lock()
        self.stub = stub
        queued = []
        recorded = []
        stoppedCount = 0
        stateLock.unlock()
    }

    /// Installs one stub per request, in order, for multi-round tool loops.
    /// The last stub is reused if the service makes more requests than stubs.
    static func installSequence(_ stubs: [Stub]) {
        stateLock.lock()
        self.stub = stubs.last
        queued = stubs
        recorded = []
        stoppedCount = 0
        stateLock.unlock()
    }

    static func recordedRequests() -> [Recorded] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return recorded
    }

    static func stopCount() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stoppedCount
    }

    private static func currentStub() -> Stub? {
        stateLock.lock()
        defer { stateLock.unlock() }
        if !queued.isEmpty {
            return queued.removeFirst()
        }
        return stub
    }

    private static func record(_ request: URLRequest) {
        stateLock.lock()
        recorded.append(Recorded(request: request, body: bodyData(of: request)))
        stateLock.unlock()
    }

    private static func noteStopped() {
        stateLock.lock()
        stoppedCount += 1
        stateLock.unlock()
    }

    private static func bodyData(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: bufferSize)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data.isEmpty ? nil : data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private let stateLock = NSLock()
    private var stopped = false

    private var isStopped: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }

    private func markStopped() {
        stateLock.lock()
        stopped = true
        stateLock.unlock()
    }

    /// Sleeps in small increments so cancellation is noticed promptly.
    private func waitUnlessStopped(_ seconds: TimeInterval) -> Bool {
        guard seconds > 0 else { return !isStopped }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if isStopped { return false }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return !isStopped
    }

    override func startLoading() {
        Self.record(request)
        guard let stub = Self.currentStub() else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        // Deliver asynchronously, like a real network stack: callbacks must
        // happen after `startLoading()` returns and after URLSession has set up
        // its byte stream.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            if let error = stub.error {
                self.client?.urlProtocol(self, didFailWithError: error)
                return
            }
            guard let url = self.request.url,
                  let http = HTTPURLResponse(
                    url: url,
                    statusCode: stub.statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: stub.headers
                  ) else {
                self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            self.client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            for chunk in stub.chunks {
                guard self.waitUnlessStopped(chunk.delay), !self.isStopped else { return }
                self.client?.urlProtocol(self, didLoad: chunk.data)
            }
            guard !self.isStopped else { return }
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        if !isStopped {
            markStopped()
            Self.noteStopped()
        }
    }
}

// MARK: - Helpers

private func makeStubSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    configuration.timeoutIntervalForRequest = 10
    configuration.timeoutIntervalForResource = 20
    return URLSession(configuration: configuration)
}

private func makeChatRequest(
    conversationID: UUID = UUID(),
    prompt: String = "Hello",
    history: [ChatMessage] = []
) -> ChatRequest {
    ChatRequest(conversationID: conversationID, prompt: prompt, history: history)
}

private func sseChunk(_ json: String) -> Data {
    Data("data: \(json)\n\n".utf8)
}

private func deltaText(_ events: [AgentEvent]) -> String {
    events.reduce(into: "") { result, event in
        if case .textDelta(let text) = event {
            result += text
        }
    }
}

private func failureMessage(_ events: [AgentEvent]) -> String? {
    for event in events.reversed() {
        if case .runFailed(let message) = event {
            return message
        }
    }
    return nil
}

@MainActor
private func collectEvents(
    _ stream: AsyncThrowingStream<AgentEvent, Error>
) async -> (events: [AgentEvent], error: Error?) {
    var events: [AgentEvent] = []
    do {
        for try await event in stream {
            events.append(event)
        }
        return (events, nil)
    } catch {
        return (events, error)
    }
}

private func providerConfig(
    _ provider: LLMProvider,
    model: String? = nil,
    baseURL: String? = nil,
    apiKey: String? = "test-key"
) -> ProviderConfiguration {
    ProviderConfiguration(
        provider: provider,
        model: model ?? provider.defaultModel,
        baseURL: baseURL ?? provider.defaultBaseURL ?? "",
        apiKey: apiKey
    )
}

// MARK: - LiveChatService

@MainActor
private final class EventLog {
    var events: [AgentEvent] = []
}

@MainActor
func runLiveChatServiceTests(_ runner: TestRunner) async {
    await runner.run("live service streams SSE deltas incrementally and sends provider headers") {
        let conversationID = UUID()
        let firstEvent = #"data: {"choices":[{"delta":{"reasoning":"hidden plan","content":"Hel"}}]}"# + "\n\n"
        let secondEvent = #"data: {"choices":[{"delta":{"content":"lo"}}]}"# + "\n\n"
        let doneEvent = "data: [DONE]\n\n"

        // Split the first SSE event across two transport chunks to prove the
        // parser reassembles lines that arrive in pieces.
        let firstBytes = Data(firstEvent.utf8)
        let splitIndex = firstBytes.count / 2
        let partA = Data(firstBytes.prefix(splitIndex))
        let partB = Data(firstBytes.suffix(from: splitIndex))

        StubURLProtocol.install(StubURLProtocol.Stub(chunks: [
            (delay: 0, data: partA),
            (delay: 0.05, data: partB),
            (delay: 0.05, data: Data(secondEvent.utf8)),
            (delay: 0.05, data: Data(doneEvent.utf8))
        ]))

        let service = LiveChatService(session: makeStubSession())
        let config = providerConfig(.openrouter, apiKey: "  sk-or-test  ")
        let request = makeChatRequest(
            conversationID: conversationID,
            prompt: "Help me plan my job search",
            history: [
                ChatMessage(conversationID: conversationID, role: .user, text: "I build Rust services.", status: .complete, sequence: 0),
                ChatMessage(conversationID: conversationID, role: .assistant, text: "Great background.", status: .complete, sequence: 1)
            ]
        )

        let result = await collectEvents(service.streamReply(for: request, configuration: config))
        runner.expectNil(result.error, "a completed SSE stream should not throw")
        let events = result.events
        runner.expectEqual(events.count, 4, "expected runStarted, two deltas and runCompleted; got \(events)")
        if events.count == 4 {
            if case .runStarted = events[0] {} else { runner.expect(false, "first event should be runStarted") }
            runner.expectEqual(events[1], .textDelta("Hel"))
            runner.expectEqual(events[2], .textDelta("lo"))
            runner.expectEqual(events[3], .runCompleted)
        }
        runner.expectEqual(deltaText(events), "Hello", "reasoning fields must not leak into the reply")

        let recorded = StubURLProtocol.recordedRequests()
        runner.expectEqual(recorded.count, 1)
        guard let sent = recorded.first else { return }
        runner.expectEqual(sent.request.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        runner.expectEqual(sent.request.httpMethod, "POST")
        runner.expectEqual(sent.request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-or-test")
        runner.expectEqual(sent.request.value(forHTTPHeaderField: "User-Agent"), LiveChatService.userAgent)
        runner.expectEqual(sent.request.value(forHTTPHeaderField: "X-Title"), "JobPilot")
        runner.expectEqual(sent.request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        runner.expectNil(sent.request.value(forHTTPHeaderField: "x-opencode-session"))

        if let body = sent.body,
           let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            runner.expectEqual(json["model"] as? String, "openrouter/free")
            runner.expectEqual(json["stream"] as? Bool, true)
            let messages = json["messages"] as? [[String: String]] ?? []
            runner.expectEqual(messages.count, 4)
            runner.expectEqual(messages.first?["role"], "system")
            runner.expectEqual(messages.last?["role"], "user")
            runner.expectEqual(messages.last?["content"], "Help me plan my job search")
            runner.expectEqual(messages[1]["content"], "I build Rust services.")
            runner.expectEqual(messages[2]["content"], "Great background.")
        } else {
            runner.expect(false, "the recorded request should carry a JSON body")
        }
    }

    await runner.run("live service delivers deltas as they arrive rather than buffering the stream") {
        let first = sseChunk(#"{"choices":[{"delta":{"content":"first"}}]}"#)
        let second = sseChunk(#"{"choices":[{"delta":{"content":"second"}}]}"#)
        StubURLProtocol.install(StubURLProtocol.Stub(chunks: [
            (delay: 0, data: first),
            (delay: 0.35, data: second),
            (delay: 0, data: Data("data: [DONE]\n\n".utf8))
        ]))

        let service = LiveChatService(session: makeStubSession())
        let config = providerConfig(.gemini, apiKey: "gem-key")
        let stream = service.streamReply(for: makeChatRequest(prompt: "Hi"), configuration: config)

        let consumer = Task { @MainActor () -> [(text: String, at: Date)] in
            var entries: [(text: String, at: Date)] = []
            do {
                for try await event in stream {
                    if case .textDelta(let text) = event {
                        entries.append((text, Date()))
                    }
                }
            } catch {
                // Not expected in this test.
            }
            return entries
        }
        let entries = await consumer.value

        runner.expectEqual(entries.map { $0.text }, ["first", "second"])
        if entries.count == 2 {
            let gap = entries[1].at.timeIntervalSince(entries[0].at)
            runner.expect(gap >= 0.2, "second delta should arrive after the transport delay, gap was \(gap)s")
        }
    }

    await runner.run("live service falls back to a single JSON response and SSE without an event-stream header") {
        let service = LiveChatService(session: makeStubSession())
        let config = providerConfig(.gemini, apiKey: "gem-key")

        StubURLProtocol.install(StubURLProtocol.Stub(
            headers: ["Content-Type": "application/json"],
            chunks: [(
                delay: 0,
                data: Data(#"{"id":"x","choices":[{"message":{"role":"assistant","content":"pong","reasoning":"hidden"}}]}"#.utf8)
            )]
        ))
        let json = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "ping"), configuration: config))
        runner.expectNil(json.error)
        runner.expectEqual(json.events.count, 3)
        runner.expectEqual(deltaText(json.events), "pong")
        runner.expectEqual(json.events.last, .runCompleted)

        // Some OpenAI-compatible servers stream SSE with a generic Content-Type.
        let sseBody = "data: {\"choices\":[{\"delta\":{\"content\":\"sse \"}}]}\n\n"
            + "data: {\"choices\":[{\"delta\":{\"content\":\"as text\"}}]}\n\n"
            + "data: [DONE]\n\n"
        StubURLProtocol.install(StubURLProtocol.Stub(
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            chunks: [(delay: 0, data: Data(sseBody.utf8))]
        ))
        let text = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "ping"), configuration: config))
        runner.expectNil(text.error)
        runner.expectEqual(deltaText(text.events), "sse as text")
        runner.expectEqual(text.events.last, .runCompleted)
    }

    await runner.run("live service reports empty replies and unreadable responses as failures") {
        let service = LiveChatService(session: makeStubSession())
        let config = providerConfig(.gemini, apiKey: "gem-key")

        StubURLProtocol.install(StubURLProtocol.Stub(chunks: [
            (delay: 0, data: Data("data: [DONE]\n\n".utf8))
        ]))
        let empty = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "Hi"), configuration: config))
        runner.expectNil(empty.error)
        runner.expectEqual(empty.events.count, 2)
        runner.expect(!empty.events.contains(.runCompleted), "an empty reply must not mark the run complete")
        let emptyMessage = failureMessage(empty.events)
        runner.expect(emptyMessage?.contains("Google Gemini returned an empty reply") == true, "got \(emptyMessage ?? "nil")")
        runner.expect(emptyMessage?.contains("Settings → Providers") == true)

        StubURLProtocol.install(StubURLProtocol.Stub(
            headers: ["Content-Type": "application/json"],
            chunks: [(delay: 0, data: Data("not json at all".utf8))]
        ))
        let garbage = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "Hi"), configuration: config))
        runner.expectEqual(garbage.events.count, 2)
        let garbageMessage = failureMessage(garbage.events)
        runner.expect(garbageMessage?.contains("unexpected response") == true, "got \(garbageMessage ?? "nil")")
    }

    await runner.run("live service maps HTTP and transport errors with provider details and redaction") {
        let service = LiveChatService(session: makeStubSession())
        let conversationID = UUID()
        let openCode = providerConfig(.opencode, apiKey: "sk-oc-secret")

        StubURLProtocol.install(StubURLProtocol.Stub(
            statusCode: 401,
            headers: ["Content-Type": "application/json"],
            chunks: [(delay: 0, data: Data(#"{"error":{"type":"authentication_error","message":"Incorrect API key provided: sk-oc-secret"}}"#.utf8))]
        ))
        let unauthorized = await collectEvents(service.streamReply(
            for: makeChatRequest(conversationID: conversationID, prompt: "Hi"),
            configuration: openCode
        ))
        runner.expectNil(unauthorized.error)
        runner.expectEqual(unauthorized.events.count, 2)
        let unauthorizedMessage = failureMessage(unauthorized.events) ?? ""
        runner.expect(unauthorizedMessage.contains("OpenCode rejected the API key (401)"), unauthorizedMessage)
        runner.expect(unauthorizedMessage.contains(": Incorrect API key provided: [redacted]"), unauthorizedMessage)
        runner.expect(unauthorizedMessage.contains("Check the key in Settings → Providers."), unauthorizedMessage)
        runner.expect(!unauthorizedMessage.contains("sk-oc-secret"), "API keys must never appear in errors")

        let recorded = StubURLProtocol.recordedRequests()
        runner.expectEqual(recorded.count, 1)
        runner.expectEqual(
            recorded.first?.request.value(forHTTPHeaderField: "x-opencode-session"),
            conversationID.uuidString
        )
        runner.expectEqual(recorded.first?.request.value(forHTTPHeaderField: "User-Agent"), LiveChatService.userAgent)
        runner.expectEqual(recorded.first?.request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-oc-secret")

        StubURLProtocol.install(StubURLProtocol.Stub(
            statusCode: 429,
            headers: ["Content-Type": "application/json"],
            chunks: [(delay: 0, data: Data(#"{"error":{"message":"Rate limit exceeded"}}"#.utf8))]
        ))
        let limited = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "Hi"), configuration: openCode))
        let limitedMessage = failureMessage(limited.events) ?? ""
        runner.expect(limitedMessage.contains("OpenCode rate-limited this request (429): Rate limit exceeded."), limitedMessage)
        runner.expect(limitedMessage.contains("Retry"), limitedMessage)

        StubURLProtocol.install(StubURLProtocol.Stub(
            statusCode: 403,
            headers: ["Content-Type": "text/html"],
            chunks: [(delay: 0, data: Data("<html><body><h1>Forbidden</h1></body></html>".utf8))]
        ))
        let denied = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "Hi"), configuration: openCode))
        let deniedMessage = failureMessage(denied.events) ?? ""
        runner.expect(deniedMessage.contains("OpenCode denied access (403): Forbidden."), deniedMessage)
        runner.expect(!deniedMessage.contains("<html>"), "HTML error pages should be reduced to text")

        StubURLProtocol.install(StubURLProtocol.Stub(error: URLError(.timedOut)))
        let timedOut = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "Hi"), configuration: openCode))
        let timedOutMessage = failureMessage(timedOut.events) ?? ""
        runner.expectEqual(timedOutMessage, "OpenCode took too long to respond. Check your connection, then Retry.")
    }

    await runner.run("live service rejects incomplete configuration before making a request") {
        StubURLProtocol.install(StubURLProtocol.Stub())
        let service = LiveChatService(session: makeStubSession())

        let missingKey = ProviderConfiguration(
            provider: .gemini,
            model: "gemini-helium",
            baseURL: LLMProvider.gemini.defaultBaseURL ?? "",
            apiKey: nil
        )
        let missingKeyResult = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "Hi"), configuration: missingKey))
        runner.expectNil(missingKeyResult.error)
        runner.expectEqual(missingKeyResult.events.count, 2)
        runner.expect(failureMessage(missingKeyResult.events)?.contains("No Google Gemini API key") == true)

        let missingModel = ProviderConfiguration(
            provider: .openrouter,
            model: "   ",
            baseURL: LLMProvider.openrouter.defaultBaseURL ?? "",
            apiKey: "or-key"
        )
        let missingModelResult = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "Hi"), configuration: missingModel))
        runner.expectEqual(missingModelResult.events.count, 2)
        runner.expect(failureMessage(missingModelResult.events)?.contains("model name") == true)

        let badURL = ProviderConfiguration(provider: .custom, model: "llama3", baseURL: "not a url", apiKey: nil)
        let badURLResult = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "Hi"), configuration: badURL))
        runner.expectEqual(badURLResult.events.count, 2)
        runner.expect(failureMessage(badURLResult.events)?.contains("base URL") == true)

        runner.expect(StubURLProtocol.recordedRequests().isEmpty, "invalid configurations must not reach the network")
    }

    await runner.run("cancelling a live stream stops the run promptly") {
        let first = sseChunk(#"{"choices":[{"delta":{"content":"partial"}}]}"#)
        let second = sseChunk(#"{"choices":[{"delta":{"content":"never"}}]}"#)
        StubURLProtocol.install(StubURLProtocol.Stub(chunks: [
            (delay: 0, data: first),
            (delay: 2.5, data: second),
            (delay: 0, data: Data("data: [DONE]\n\n".utf8))
        ]))

        let service = LiveChatService(session: makeStubSession())
        let config = providerConfig(.gemini, apiKey: "gem-key")
        let stream = service.streamReply(for: makeChatRequest(prompt: "Hello"), configuration: config)
        let log = EventLog()

        let consumer = Task { @MainActor in
            do {
                for try await event in stream {
                    log.events.append(event)
                }
            } catch {
                // Cancellation is expected.
            }
        }

        // Wait (without blocking the main actor) until the first delta arrives,
        // then cancel just as the user would by pressing Stop.
        let sawPartial = await waitUntil(timeout: 3.0) {
            log.events.contains { event in
                if case .textDelta("partial") = event { return true }
                return false
            }
        }
        runner.expect(sawPartial, "the first delta should be delivered before cancellation")

        let cancelledAt = Date()
        consumer.cancel()
        await consumer.value
        let elapsed = Date().timeIntervalSince(cancelledAt)

        runner.expect(elapsed < 1.2, "cancelled stream should end promptly; took \(elapsed)s")
        runner.expect(!log.events.contains(.runCompleted), "a cancelled stream must not emit runCompleted")
        for event in log.events {
            if case .textDelta(let text) = event {
                runner.expect(text != "never", "no deltas should arrive after cancellation")
            }
        }

        // The underlying URL loading task should also be torn down.
        var stopped = false
        let stopDeadline = Date().addingTimeInterval(1.5)
        while Date() < stopDeadline {
            if StubURLProtocol.stopCount() > 0 {
                stopped = true
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        runner.expect(stopped, "cancelling the consumer should cancel the URL loading task")
    }
}

// MARK: - RoutedChatService

@MainActor
func runRoutedChatServiceTests(_ runner: TestRunner) async {
    await runner.run("routed service switches between mock and live per request") {
        StubURLProtocol.install(StubURLProtocol.Stub())
        let box = ProviderConfigurationBox(configuration: .mock)
        let router = RoutedChatService(
            mock: MockChatService(chunkDelayNanoseconds: 0),
            live: LiveChatService(session: makeStubSession()),
            configuration: { box.snapshot() }
        )
        let conversationID = UUID()

        // 1. Mock configuration: local reply, no network.
        let mockResult = await collectEvents(router.streamReply(for: makeChatRequest(
            conversationID: conversationID,
            prompt: "Help me plan my job search"
        )))
        runner.expectNil(mockResult.error)
        runner.expect(deltaText(mockResult.events).contains("mock planning reply"), "mock reply expected")
        runner.expectEqual(mockResult.events.last, .runCompleted)
        runner.expect(StubURLProtocol.recordedRequests().isEmpty, "mock runs must not touch the network")

        // 2. Live configuration applied without restarting anything.
        StubURLProtocol.install(StubURLProtocol.Stub(chunks: [
            (delay: 0, data: sseChunk(#"{"choices":[{"delta":{"content":"Live reply"}}]}"#)),
            (delay: 0, data: Data("data: [DONE]\n\n".utf8))
        ]))
        box.update(providerConfig(.gemini, apiKey: "gem-key"))
        let liveResult = await collectEvents(router.streamReply(for: makeChatRequest(
            conversationID: conversationID,
            prompt: "Help me plan my job search"
        )))
        runner.expectNil(liveResult.error)
        runner.expectEqual(deltaText(liveResult.events), "Live reply")
        runner.expectEqual(liveResult.events.last, .runCompleted)

        let recorded = StubURLProtocol.recordedRequests()
        runner.expectEqual(recorded.count, 1)
        runner.expectEqual(
            recorded.first?.request.url?.absoluteString,
            "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        )
        runner.expectEqual(recorded.first?.request.value(forHTTPHeaderField: "Authorization"), "Bearer gem-key")
        runner.expectNil(recorded.first?.request.value(forHTTPHeaderField: "x-opencode-session"))

        // 3. Back to mock: no additional live requests.
        box.update(.mock)
        let mockAgain = await collectEvents(router.streamReply(for: makeChatRequest(
            conversationID: conversationID,
            prompt: "One more"
        )))
        runner.expect(deltaText(mockAgain.events).contains("mock planning reply"), "mock reply expected after switching back")
        runner.expectEqual(StubURLProtocol.recordedRequests().count, 1)

        // 4. Approval promises still resolve through the mock service.
        do {
            try await router.respondToApproval(id: UUID(), decision: .approve)
            runner.expect(false, "unknown approval ids should throw")
        } catch let error as ChatServiceError {
            runner.expectEqual(error, .unknownOrFinishedApproval)
        } catch {
            runner.expect(false, "unexpected error: \(error)")
        }
    }

    await runner.run("live configuration box is thread-safe and snapshots values") {
        let box = ProviderConfigurationBox(configuration: .mock)
        runner.expectEqual(box.snapshot(), .mock)

        let config = providerConfig(.openrouter, model: "openrouter/free", apiKey: "or-key")
        box.update(config)
        runner.expectEqual(box.snapshot(), config)

        // Concurrent reads/writes should never crash or tear.
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "jobpilot.tests.configbox", attributes: .concurrent)
        for index in 0..<20 {
            queue.async(group: group) {
                if index % 2 == 0 {
                    box.update(config)
                } else {
                    _ = box.snapshot()
                }
            }
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            group.notify(queue: queue) {
                continuation.resume()
            }
        }
        runner.expectEqual(box.snapshot(), config)
    }
}

// MARK: - Live tool-calling loop

private final class FakeToolRuntime: AgentToolRuntime, @unchecked Sendable {
    private let lock = NSLock()
    private var definitionList: [ToolDefinition]
    private var enabled: Bool
    private var results: [String: Result<ToolExecutionResult, Error>]
    private var calls: [(name: String, argumentsJSON: String)] = []

    init(
        definitions: [ToolDefinition],
        enabled: Bool = true,
        results: [String: Result<ToolExecutionResult, Error>] = [:]
    ) {
        self.definitionList = definitions
        self.enabled = enabled
        self.results = results
    }

    func toolsEnabled() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return enabled
    }

    func definitions() async -> [ToolDefinition] {
        lock.lock(); defer { lock.unlock() }
        return definitionList
    }

    func execute(name: String, argumentsJSON: String) async throws -> ToolExecutionResult {
        lock.lock()
        calls.append((name, argumentsJSON))
        let result = results[name]
        lock.unlock()
        switch result {
        case .success(let value)?:
            return value
        case .failure(let error)?:
            throw error
        case .none:
            return ToolExecutionResult(summary: "\(name) ok", modelContent: "{\"tool\":\"\(name)\"}")
        }
    }

    func skillNames() -> [String] { [] }

    func systemPromptContext(for request: ChatRequest, forcedSkillName: String?) -> String { "" }

    func recordedCalls() -> [(name: String, argumentsJSON: String)] {
        lock.lock(); defer { lock.unlock() }
        return calls
    }
}

@MainActor
private final class LiveEventCollector {
    var events: [AgentEvent] = []
    var finished = false
    private var task: Task<Void, Never>?

    func start(_ stream: AsyncThrowingStream<AgentEvent, Error>) {
        task = Task { @MainActor in
            do {
                for try await event in stream {
                    self.events.append(event)
                }
            } catch {}
            self.finished = true
        }
    }

    func cancel() {
        task?.cancel()
    }

    func hasApprovalRequest() -> Bool {
        events.contains { if case .approvalRequested = $0 { return true }; return false }
    }

    func approvalRequest() -> ToolApprovalRequest? {
        for event in events {
            if case .approvalRequested(let request) = event { return request }
        }
        return nil
    }
}

private func toolDefinition(
    _ name: String,
    risk: ToolRisk = .low,
    requiresApproval: Bool = false
) -> ToolDefinition {
    ToolDefinition(
        name: name,
        title: name,
        description: "Test tool \(name)",
        parameters: ["type": "object", "properties": [:], "required": []],
        risk: risk,
        requiresApproval: requiresApproval,
        source: .builtIn
    )
}

private func sseToolCall(
    id: String = "call_1",
    name: String,
    arguments: String,
    index: Int = 0
) -> Data {
    let escapedName = name
    let argsJSON = arguments.replacingOccurrences(of: "\"", with: "\\\"")
    let payload = "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":\(index),\"id\":\"\(id)\",\"type\":\"function\",\"function\":{\"name\":\"\(escapedName)\",\"arguments\":\"\(argsJSON)\"}}]},\"finish_reason\":\"tool_calls\"}]}"
    return Data("data: \(payload)\n\ndata: [DONE]\n\n".utf8)
}

private func sseText(_ text: String) -> Data {
    let escaped = text.replacingOccurrences(of: "\"", with: "\\\"")
    let payload = "{\"choices\":[{\"delta\":{\"content\":\"\(escaped)\"},\"finish_reason\":null}]}"
    return Data("data: \(payload)\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8)
}

private func requestBodyJSON(_ index: Int) -> [String: Any]? {
    let recorded = StubURLProtocol.recordedRequests()
    guard index < recorded.count, let body = recorded[index].body else { return nil }
    return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
}

@MainActor
func runLiveToolLoopTests(_ runner: TestRunner) async {
    await runner.run("live run executes read-only tools automatically and feeds the result back") {
        let searchDef = toolDefinition("search_jobs")
        let runtime = FakeToolRuntime(
            definitions: [searchDef],
            results: ["search_jobs": .success(ToolExecutionResult(
                summary: "Found 2 jobs for rust.",
                modelContent: "{\"jobs\":[{\"id\":\"remotive:1\"}]}"
            ))]
        )
        let service = LiveChatService(session: makeStubSession(), runtime: runtime, approvalPollNanoseconds: 5_000_000)
        let config = providerConfig(.openrouter, apiKey: "or-key")

        // Round 1 streams arguments in two fragments; round 2 answers with text.
        let firstChunk = "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_abc\",\"type\":\"function\",\"function\":{\"name\":\"search_jobs\",\"arguments\":\"{\\\"query\\\":\"}}]}}]}\n\n"
        let secondChunk = "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"\\\"rust\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n"
        StubURLProtocol.installSequence([
            StubURLProtocol.Stub(chunks: [
                (delay: 0, data: Data(firstChunk.utf8)),
                (delay: 0, data: Data(secondChunk.utf8))
            ]),
            StubURLProtocol.Stub(chunks: [(delay: 0, data: sseText("Here are jobs."))])
        ])

        let outcome = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "Find rust jobs"), configuration: config))
        runner.expectNil(outcome.error)
        runner.expectEqual(deltaText(outcome.events), "Here are jobs.")
        runner.expectEqual(outcome.events.last, .runCompleted)

        // Tool card lifecycle: invoked running → started → finished with summary.
        let invoked = outcome.events.contains { event in
            if case .toolInvoked(let call) = event { return call.toolName == "search_jobs" && call.status == .running }
            return false
        }
        runner.expect(invoked, "expected a running toolInvoked card for the read-only tool")
        let started = outcome.events.contains { if case .toolStarted(_, let name) = $0 { return name == "search_jobs" }; return false }
        let finished = outcome.events.contains { if case .toolFinished(_, let summary) = $0 { return summary.contains("Found 2 jobs") }; return false }
        runner.expect(started, "read-only tool should start automatically")
        runner.expect(finished, "read-only tool should finish with its summary")
        runner.expect(!outcome.events.contains { if case .approvalRequested = $0 { return true }; return false }, "read-only tools must not ask for approval")

        let calls = runtime.recordedCalls()
        runner.expectEqual(calls.count, 1)
        runner.expectEqual(calls.first?.name, "search_jobs")
        runner.expectEqual(calls.first?.argumentsJSON, "{\"query\":\"rust\"}")

        let recorded = StubURLProtocol.recordedRequests()
        runner.expectEqual(recorded.count, 2)

        // Request 1 advertises tools and tool_choice: auto.
        let firstBody = requestBodyJSON(0)
        let firstTools = firstBody?["tools"] as? [[String: Any]]
        runner.expectEqual(firstTools?.count, 1)
        runner.expectEqual(firstBody?["tool_choice"] as? String, "auto")

        // Request 2 carries the assistant tool_calls turn and the tool result.
        let secondBody = requestBodyJSON(1)
        let messages = secondBody?["messages"] as? [[String: Any]]
        let assistant = messages?.first { ($0["role"] as? String) == "assistant" && $0["tool_calls"] != nil }
        let toolMessage = messages?.first { ($0["role"] as? String) == "tool" }
        runner.expect(assistant != nil, "assistant message with tool_calls should be sent back")
        runner.expectEqual(toolMessage?["tool_call_id"] as? String, "call_abc")
        runner.expect((toolMessage?["content"] as? String)?.contains("remotive:1") == true, "tool result should be sent back to the model")
        if let calls = assistant?["tool_calls"] as? [[String: Any]],
           let fn = calls.first?["function"] as? [String: Any] {
            runner.expectEqual(fn["name"] as? String, "search_jobs")
            runner.expectEqual(fn["arguments"] as? String, "{\"query\":\"rust\"}")
        } else {
            runner.expect(false, "assistant tool_calls should include function name and arguments")
        }
    }

    await runner.run("live run pauses write tools for approval, approves once and reports the result") {
        let writeDef = toolDefinition("prepare_application", risk: .medium, requiresApproval: true)
        let runtime = FakeToolRuntime(
            definitions: [writeDef],
            results: ["prepare_application": .success(ToolExecutionResult(
                summary: "Prepared application package app-1.",
                modelContent: "{\"application_id\":\"app-1\"}"
            ))]
        )
        let service = LiveChatService(session: makeStubSession(), runtime: runtime, approvalPollNanoseconds: 5_000_000)
        StubURLProtocol.installSequence([
            StubURLProtocol.Stub(chunks: [(delay: 0, data: sseToolCall(id: "call_prep", name: "prepare_application", arguments: "{\"job_id\":\"remotive:1\"}"))]),
            StubURLProtocol.Stub(chunks: [(delay: 0, data: sseText("Saved the package."))])
        ])
        let collector = LiveEventCollector()
        collector.start(service.streamReply(for: makeChatRequest(prompt: "Prepare an application"), configuration: providerConfig(.openrouter, apiKey: "or-key")))

        let gotRequest = await waitUntil { collector.hasApprovalRequest() }
        runner.expect(gotRequest, "approval card should appear for prepare_application")
        guard let request = collector.approvalRequest() else { return }
        runner.expectEqual(request.risk, .medium)
        runner.expectEqual(request.toolName, "prepare_application")
        runner.expectEqual(request.argumentsJSON, "{\"job_id\":\"remotive:1\"}")
        runner.expect(runtime.recordedCalls().isEmpty, "tool must not run before approval")

        let accepted = service.resolveApproval(id: request.id, decision: .approve)
        runner.expect(accepted, "pending live approval should resolve")
        let finished = await waitUntil { collector.finished }
        runner.expect(finished, "run should finish after approval and second model round")
        runner.expectEqual(deltaText(collector.events), "Saved the package.")
        runner.expectEqual(collector.events.last, .runCompleted)
        runner.expect(collector.events.contains { if case .approvalResolved(let id, let decision) = $0 { return id == request.id && decision == .approve }; return false }, "approvalResolved approve expected")
        runner.expect(collector.events.contains { if case .toolFinished(_, let summary) = $0 { return summary.contains("app-1") }; return false }, "toolFinished summary expected")
        runner.expectEqual(runtime.recordedCalls().count, 1)
        runner.expect(!service.resolveApproval(id: request.id, decision: .approve), "resolved approval id is no longer pending")
    }

    await runner.run("denying an approval sends a denied tool result and skips execution") {
        let writeDef = toolDefinition("submit_application", risk: .high, requiresApproval: true)
        let runtime = FakeToolRuntime(definitions: [writeDef])
        let service = LiveChatService(session: makeStubSession(), runtime: runtime, approvalPollNanoseconds: 5_000_000)
        StubURLProtocol.installSequence([
            StubURLProtocol.Stub(chunks: [(delay: 0, data: sseToolCall(id: "call_sub", name: "submit_application", arguments: "{\"application_id\":\"app-1\"}"))]),
            StubURLProtocol.Stub(chunks: [(delay: 0, data: sseText("Okay, not submitted."))])
        ])
        let collector = LiveEventCollector()
        collector.start(service.streamReply(for: makeChatRequest(prompt: "Submit it"), configuration: providerConfig(.openrouter, apiKey: "or-key")))
        let gotRequest = await waitUntil { collector.hasApprovalRequest() }
        runner.expect(gotRequest)
        guard let request = collector.approvalRequest() else { return }
        runner.expectEqual(request.risk, .high)
        runner.expect(service.resolveApproval(id: request.id, decision: .deny), "deny should resolve the pending approval")
        let finished = await waitUntil { collector.finished }
        runner.expect(finished)
        runner.expectEqual(deltaText(collector.events), "Okay, not submitted.")
        runner.expectEqual(collector.events.last, .runCompleted)
        runner.expect(runtime.recordedCalls().isEmpty, "denied tool must not execute")
        runner.expect(!collector.events.contains { if case .toolStarted = $0 { return true }; return false }, "denied tool must not start")

        let secondBody = requestBodyJSON(1)
        let toolMessage = (secondBody?["messages"] as? [[String: Any]])?.first { ($0["role"] as? String) == "tool" }
        runner.expectEqual(toolMessage?["tool_call_id"] as? String, "call_sub")
        runner.expect((toolMessage?["content"] as? String)?.contains("\"denied\"") == true, "denial should be sent back as a denied tool result")
    }

    await runner.run("unknown tools and runtime failures become failed cards and error tool messages") {
        let failingDef = toolDefinition("search_jobs")
        let runtime = FakeToolRuntime(
            definitions: [failingDef],
            results: ["search_jobs": .failure(ToolExecutionError.failed("boards are down"))]
        )
        let service = LiveChatService(session: makeStubSession(), runtime: runtime, approvalPollNanoseconds: 5_000_000)
        StubURLProtocol.installSequence([
            StubURLProtocol.Stub(chunks: [(delay: 0, data: sseToolCall(id: "call_missing", name: "launch_rocket", arguments: "{}"))]),
            StubURLProtocol.Stub(chunks: [(delay: 0, data: sseText("That tool isn't available."))])
        ])
        let first = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "Go"), configuration: providerConfig(.openrouter, apiKey: "or-key")))
        runner.expectNil(first.error)
        runner.expectEqual(deltaText(first.events), "That tool isn't available.")
        let failedCard = first.events.contains { event in
            if case .toolInvoked(let call) = event { return call.toolName == "launch_rocket" && call.status == .failed }
            return false
        }
        runner.expect(failedCard, "unknown tool should show a failed card")
        let unknownMessage = (requestBodyJSON(1)?["messages"] as? [[String: Any]])?.first { ($0["role"] as? String) == "tool" }
        runner.expect((unknownMessage?["content"] as? String)?.contains("isn't available") == true, "unknown tool error should be sent back to the model")

        // Runtime failure: the tool runs, fails, and the model still gets the error.
        StubURLProtocol.installSequence([
            StubURLProtocol.Stub(chunks: [(delay: 0, data: sseToolCall(id: "call_search", name: "search_jobs", arguments: "{\"query\":\"rust\"}"))]),
            StubURLProtocol.Stub(chunks: [(delay: 0, data: sseText("The boards are down."))])
        ])
        let second = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "Find rust jobs"), configuration: providerConfig(.openrouter, apiKey: "or-key")))
        runner.expectEqual(deltaText(second.events), "The boards are down.")
        runner.expect(second.events.contains { if case .toolFailed(_, let message) = $0 { return message.contains("boards are down") }; return false }, "toolFailed should carry the error")
        runner.expect(!second.events.contains { if case .approvalRequested = $0 { return true }; return false }, "read-only failure still needs no approval")
        let failedMessage = (requestBodyJSON(1)?["messages"] as? [[String: Any]])?.last { ($0["role"] as? String) == "tool" }
        runner.expect((failedMessage?["content"] as? String)?.contains("\"status\":\"failed\"") == true, "failed tool result should say failed")
    }

    await runner.run("tool loops stop after the configured maximum number of rounds") {
        let loopDef = toolDefinition("search_jobs")
        let runtime = FakeToolRuntime(definitions: [loopDef])
        let service = LiveChatService(session: makeStubSession(), runtime: runtime, maxModelRounds: 1, approvalPollNanoseconds: 5_000_000)
        StubURLProtocol.install(StubURLProtocol.Stub(chunks: [
            (delay: 0, data: sseToolCall(id: "call_loop", name: "search_jobs", arguments: "{\"query\":\"rust\"}"))
        ]))
        let outcome = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "Loop"), configuration: providerConfig(.openrouter, apiKey: "or-key")))
        runner.expectNil(outcome.error)
        let message = failureMessage(outcome.events)
        runner.expect(message?.contains("Stopped after 1 tool rounds") == true, "got \(message ?? "nil")")
        runner.expect(!outcome.events.contains(.runCompleted), "loop stop must not complete the run")
    }

    await runner.run("tools disabled sends no tools and leaves text-only runs unchanged") {
        let runtime = FakeToolRuntime(definitions: [toolDefinition("search_jobs")], enabled: false)
        let service = LiveChatService(session: makeStubSession(), runtime: runtime, approvalPollNanoseconds: 5_000_000)
        StubURLProtocol.install(StubURLProtocol.Stub(chunks: [(delay: 0, data: sseText("plain answer"))]))
        let outcome = await collectEvents(service.streamReply(for: makeChatRequest(prompt: "Hi"), configuration: providerConfig(.openrouter, apiKey: "or-key")))
        runner.expectEqual(deltaText(outcome.events), "plain answer")
        runner.expectEqual(outcome.events.last, .runCompleted)
        let body = requestBodyJSON(0)
        runner.expectNil(body?["tools"])
        runner.expectNil(body?["tool_choice"])
        let messages = body?["messages"] as? [[String: Any]]
        runner.expectEqual(messages?.first?["role"] as? String, "system")
        runner.expectEqual(messages?.last?["content"] as? String, "Hi")
    }

    await runner.run("cancelling while awaiting approval ends cleanly and clears the pending id") {
        let writeDef = toolDefinition("prepare_application", risk: .medium, requiresApproval: true)
        let runtime = FakeToolRuntime(definitions: [writeDef])
        let service = LiveChatService(session: makeStubSession(), runtime: runtime, approvalPollNanoseconds: 5_000_000)
        StubURLProtocol.install(StubURLProtocol.Stub(chunks: [
            (delay: 0, data: sseToolCall(id: "call_cancel", name: "prepare_application", arguments: "{\"job_id\":\"remotive:1\"}"))
        ]))
        let collector = LiveEventCollector()
        collector.start(service.streamReply(for: makeChatRequest(prompt: "Prepare"), configuration: providerConfig(.openrouter, apiKey: "or-key")))
        let gotRequest = await waitUntil { collector.hasApprovalRequest() }
        runner.expect(gotRequest)
        guard let request = collector.approvalRequest() else { return }
        collector.cancel()
        let finished = await waitUntil { collector.finished }
        runner.expect(finished, "cancelled approval wait should finish promptly")
        runner.expect(runtime.recordedCalls().isEmpty, "cancelled approval must never execute the tool")
        runner.expect(!collector.events.contains { if case .toolStarted = $0 { return true }; return false }, "cancelled approval must not start the tool")
        runner.expectNil(failureMessage(collector.events), "cancellation should not surface a runFailed error")
        // A moment later the inbox entry is gone and the id cannot be resolved.
        try? await Task.sleep(nanoseconds: 80_000_000)
        runner.expect(!service.resolveApproval(id: request.id, decision: .approve), "cancelled approval id should be cleared")
    }

    await runner.run("routed service forwards live approvals and keeps mock fallback for unknown ids") {
        let writeDef = toolDefinition("prepare_application", risk: .medium, requiresApproval: true)
        let runtime = FakeToolRuntime(definitions: [writeDef])
        let live = LiveChatService(session: makeStubSession(), runtime: runtime, approvalPollNanoseconds: 5_000_000)
        let mock = MockChatService(chunkDelayNanoseconds: 0)
        let box = ProviderConfigurationBox(configuration: providerConfig(.openrouter, apiKey: "or-key"))
        let router = RoutedChatService(mock: mock, live: live, configuration: { box.snapshot() })
        StubURLProtocol.installSequence([
            StubURLProtocol.Stub(chunks: [(delay: 0, data: sseToolCall(id: "call_r", name: "prepare_application", arguments: "{\"job_id\":\"remotive:1\"}"))]),
            StubURLProtocol.Stub(chunks: [(delay: 0, data: sseText("Done."))])
        ])
        let collector = LiveEventCollector()
        collector.start(router.streamReply(for: makeChatRequest(prompt: "Prepare")))
        let gotRequest = await waitUntil { collector.hasApprovalRequest() }
        runner.expect(gotRequest)
        guard let request = collector.approvalRequest() else { return }
        do {
            try await router.respondToApproval(id: request.id, decision: .approve)
        } catch {
            runner.expect(false, "live approval routing failed: \(error)")
        }
        let finished = await waitUntil { collector.finished }
        runner.expect(finished)
        runner.expectEqual(deltaText(collector.events), "Done.")
        runner.expectEqual(runtime.recordedCalls().count, 1)

        // Unknown ids still forward to the mock service, which reports them.
        do {
            try await router.respondToApproval(id: UUID(), decision: .approve)
            runner.expect(false, "unknown approval id should throw")
        } catch let error as ChatServiceError {
            if case .unknownOrFinishedApproval = error {
                runner.expect(true)
            } else {
                runner.expect(false, "unexpected ChatServiceError: \(error)")
            }
        } catch {
            runner.expect(false, "unexpected error: \(error)")
        }
    }
}
