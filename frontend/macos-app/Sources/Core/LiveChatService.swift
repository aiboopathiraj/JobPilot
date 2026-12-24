import Foundation

enum LLMClientError: LocalizedError, Equatable {
    case http(status: Int, detail: String?)
    case streamError(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .http(let status, let detail):
            return detail.map { "HTTP \(status): \($0)" } ?? "HTTP \(status)"
        case .streamError(let detail):
            return detail
        case .invalidResponse:
            return "The provider returned an unexpected response."
        }
    }
}

/// Calls any OpenAI-compatible `/chat/completions` endpoint with `stream: true`.
///
/// Runs on an injected `URLSession` so tests can stub the transport. The
/// service is stateless between requests: provider/model/base URL/key are
/// resolved fresh for every run from the configuration passed by the router.
///
/// When a `runtime` is supplied and tools are enabled, the service runs a
/// multi-round tool loop: read-only tools execute automatically, write/submit
/// tools emit `.approvalRequested` and wait for `respondToApproval`, and tool
/// results are fed back to the model as `role: "tool"` messages.
final class LiveChatService: @unchecked Sendable {
    static let userAgent = "JobPilot/0.3 (macOS)"
    static let systemPrompt = """
    You are JobPilot, a practical job-search copilot running in a native macOS app. \
    Help with role planning, resumes, outreach, interview preparation and applications. \
    Be accurate, concise and encouraging, and use Markdown when it improves clarity.
    """

    private let session: URLSession
    private let runtime: (any AgentToolRuntime)?
    private let maxModelRounds: Int
    private let toolContentLimit: Int
    private let approvalPollNanoseconds: UInt64
    private let inbox = ApprovalInbox()

    init(
        session: URLSession? = nil,
        runtime: (any AgentToolRuntime)? = nil,
        maxModelRounds: Int = 8,
        toolContentLimit: Int = 24_000,
        approvalPollNanoseconds: UInt64 = 15_000_000
    ) {
        self.session = session ?? Self.makeEphemeralSession()
        self.runtime = runtime
        self.maxModelRounds = max(1, maxModelRounds)
        self.toolContentLimit = max(2_000, toolContentLimit)
        self.approvalPollNanoseconds = max(1_000_000, approvalPollNanoseconds)
    }

    static func makeEphemeralSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 900
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    // MARK: - ChatService-shaped streaming entry point

    func streamReply(
        for request: ChatRequest,
        configuration: ProviderConfiguration
    ) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.run(request: request, configuration: configuration, continuation: continuation)
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    /// Resolves a pending approval created by a live run. Returns `false` when
    /// the id is unknown or already resolved (the router then falls back to the
    /// mock service, which throws `unknownOrFinishedApproval`).
    func resolveApproval(id: UUID, decision: ApprovalDecision) -> Bool {
        inbox.resolve(id, decision: decision)
    }

    // MARK: - Run lifecycle

    private func run(
        request: ChatRequest,
        configuration: ProviderConfiguration,
        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    ) async {
        defer { continuation.finish() }
        continuation.yield(.runStarted(runID: UUID()))

        do {
            try Task.checkCancellation()
            if let issue = LLMConfigurationValidator.issue(for: configuration) {
                continuation.yield(.runFailed(message: issue))
                return
            }

            let runtime = self.runtime
            let toolsOn = runtime?.toolsEnabled() ?? false

            // `/skill <name>` explicitly activates a skill playbook.
            var forcedSkillName: String?
            let trimmedPrompt = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedPrompt.lowercased().hasPrefix("/skill") {
                let remainder = String(trimmedPrompt.dropFirst("/skill".count))
                let looksLikeCommand = remainder.isEmpty || remainder.first?.isWhitespace == true
                if looksLikeCommand {
                    let requested = remainder.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
                    guard toolsOn, let runtime = runtime else {
                        continuation.yield(.runFailed(message: "Skills are unavailable because tools are turned off in Settings → Tools."))
                        return
                    }
                    let available = runtime.skillNames()
                    guard !requested.isEmpty else {
                        let list = available.isEmpty ? "none" : available.joined(separator: ", ")
                        continuation.yield(.runFailed(message: "Usage: /skill <name>. Available skills: \(list)."))
                        return
                    }
                    guard let match = available.first(where: { $0.lowercased() == requested.lowercased() }) else {
                        let list = available.isEmpty ? "none" : available.joined(separator: ", ")
                        continuation.yield(.runFailed(message: "Unknown skill “\(requested)”. Available skills: \(list)."))
                        return
                    }
                    forcedSkillName = match
                }
            }

            let definitions: [ToolDefinition] = toolsOn ? await (runtime?.definitions() ?? []) : []
            let systemPrompt = Self.composedSystemPrompt(
                base: Self.systemPrompt,
                context: toolsOn ? runtime?.systemPromptContext(for: request, forcedSkillName: forcedSkillName) ?? "" : ""
            )
            var history = Self.messages(for: request, systemPrompt: systemPrompt)
            let definitionMap = Dictionary(uniqueKeysWithValues: definitions.map { ($0.name, $0) })
            var receivedAnyText = false
            var toolRounds = 0

            while true {
                try Task.checkCancellation()
                let urlRequest = try Self.makeURLRequest(
                    messages: history,
                    configuration: configuration,
                    tools: definitions,
                    conversationID: request.conversationID
                )
                let outcome = try await performRound(
                    urlRequest: urlRequest,
                    configuration: configuration,
                    continuation: continuation
                )
                guard !Task.isCancelled else { return }
                if !outcome.text.isEmpty { receivedAnyText = true }

                if outcome.toolCalls.isEmpty {
                    guard !Task.isCancelled else { return }
                    if receivedAnyText {
                        continuation.yield(.runCompleted)
                    } else {
                        continuation.yield(.runFailed(
                            message: "\(configuration.provider.displayName) returned an empty reply. Try again, or pick a different model in Settings → Providers."
                        ))
                    }
                    return
                }

                // The model asked for tools. Record its assistant turn first.
                let assistantCalls = outcome.toolCalls.map { call in
                    ChatCompletionToolCall(
                        id: call.id,
                        type: "function",
                        function: ChatCompletionToolCall.Function(name: call.name, arguments: call.rawArguments)
                    )
                }
                history.append(ChatCompletionMessage(
                    role: "assistant",
                    content: outcome.text.isEmpty ? nil : outcome.text,
                    toolCalls: assistantCalls
                ))

                if toolRounds >= maxModelRounds {
                    continuation.yield(.runFailed(
                        message: "Stopped after \(maxModelRounds) tool rounds to prevent a loop. Ask me to continue or narrow the request."
                    ))
                    return
                }

                for call in outcome.toolCalls {
                    try Task.checkCancellation()
                    let toolMessage = await handleToolCall(
                        call: call,
                        definition: definitionMap[call.name],
                        availableTools: definitions.map(\.name),
                        runtime: runtime,
                        continuation: continuation
                    )
                    guard let toolMessage = toolMessage, !Task.isCancelled else { return }
                    history.append(toolMessage)
                }
                toolRounds += 1
            }
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            guard !Task.isCancelled else { return }
            continuation.yield(.runFailed(message: Self.userMessage(for: error, configuration: configuration)))
        }
    }

    static func composedSystemPrompt(base: String, context: String) -> String {
        let trimmed = context.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        return base + "\n\n" + trimmed
    }

    // MARK: - Tool handling

    /// Returns the `role: "tool"` message to append, or `nil` when the run was cancelled.
    private func handleToolCall(
        call: AssembledToolCall,
        definition: ToolDefinition?,
        availableTools: [String],
        runtime: (any AgentToolRuntime)?,
        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    ) async -> ChatCompletionMessage? {
        let uiID = UUID()
        let rawArguments = call.rawArguments
        let displayArguments = ToolArgumentParsing.prettyArguments(rawArguments)

        guard let definition = definition else {
            let name = call.name.isEmpty ? "(missing name)" : call.name
            let message = call.name.isEmpty
                ? "The model returned a tool call without a tool name."
                : "Tool “\(call.name)” isn't available in this run."
            let card = ToolCall(
                id: uiID,
                toolName: name,
                argumentsJSON: displayArguments,
                summary: "Unavailable tool request.",
                risk: .low,
                status: .failed,
                resultSummary: message
            )
            continuation.yield(.toolInvoked(card))
            return Self.toolErrorMessage(callID: call.id, message: "\(message) Available tools: \(availableTools.joined(separator: ", ")).")
        }

        do {
            _ = try ToolArgumentParsing.parse(rawArguments)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            let card = ToolCall(
                id: uiID,
                toolName: definition.name,
                argumentsJSON: displayArguments,
                summary: definition.title,
                risk: definition.risk,
                status: .failed,
                resultSummary: message
            )
            continuation.yield(.toolInvoked(card))
            return Self.toolErrorMessage(callID: call.id, message: message)
        }

        if definition.requiresApproval {
            let approval = ToolApprovalRequest(
                id: uiID,
                toolName: definition.name,
                argumentsJSON: rawArguments,
                risk: definition.risk,
                summary: definition.approvalSummary ?? definition.description
            )
            inbox.register(uiID)
            continuation.yield(.approvalRequested(approval))
            let decision = await waitForDecision(id: uiID)
            inbox.finish(uiID)
            guard let decision = decision, !Task.isCancelled else { return nil }
            continuation.yield(.approvalResolved(id: uiID, decision: decision))

            if decision == .approve {
                continuation.yield(.toolStarted(id: uiID, name: definition.name))
                if Task.isCancelled { return nil }
                let outcome = await executeTool(name: definition.name, argumentsJSON: rawArguments, runtime: runtime)
                guard !Task.isCancelled else { return nil }
                switch outcome {
                case .success(let result):
                    continuation.yield(.toolFinished(id: uiID, summary: result.summary))
                    return ChatCompletionMessage(
                        role: "tool",
                        content: ToolArgumentParsing.capped(result.modelContent, limit: toolContentLimit),
                        toolCallID: call.id
                    )
                case .failure(let message):
                    continuation.yield(.toolFailed(id: uiID, message: message))
                    return Self.toolErrorMessage(callID: call.id, message: message)
                }
            }

            return ChatCompletionMessage(
                role: "tool",
                content: "{\"status\":\"denied\",\"message\":\"The user denied this tool call. Do not retry it or call it another way without asking first. Explain what you would have done and continue helping.\"}",
                toolCallID: call.id
            )
        }

        // Read-only tool: show the card and run immediately, no approval prompt.
        let card = ToolCall(
            id: uiID,
            toolName: definition.name,
            argumentsJSON: displayArguments,
            summary: "\(definition.title) · runs automatically (read-only)",
            risk: definition.risk,
            status: .running,
            resultSummary: nil
        )
        continuation.yield(.toolInvoked(card))
        continuation.yield(.toolStarted(id: uiID, name: definition.name))
        let outcome = await executeTool(name: definition.name, argumentsJSON: rawArguments, runtime: runtime)
        guard !Task.isCancelled else { return nil }
        switch outcome {
        case .success(let result):
            continuation.yield(.toolFinished(id: uiID, summary: result.summary))
            return ChatCompletionMessage(
                role: "tool",
                content: ToolArgumentParsing.capped(result.modelContent, limit: toolContentLimit),
                toolCallID: call.id
            )
        case .failure(let message):
            continuation.yield(.toolFailed(id: uiID, message: message))
            return Self.toolErrorMessage(callID: call.id, message: message)
        }
    }

    private enum ToolRunOutcome {
        case success(ToolExecutionResult)
        case failure(String)
    }

    private func executeTool(
        name: String,
        argumentsJSON: String,
        runtime: (any AgentToolRuntime)?
    ) async -> ToolRunOutcome {
        guard let runtime = runtime else {
            return .failure("Tools are not available in this run.")
        }
        do {
            let result = try await runtime.execute(name: name, argumentsJSON: argumentsJSON)
            return .success(result)
        } catch is CancellationError {
            return .failure("Cancelled.")
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return .failure(message)
        }
    }

    private static func toolErrorMessage(callID: String, message: String) -> ChatCompletionMessage {
        let payload: [String: JSONValue] = [
            "status": "failed",
            "error": .string(message)
        ]
        let content = JSONValue.object(payload).jsonString()
        return ChatCompletionMessage(
            role: "tool",
            content: ToolArgumentParsing.capped(content, limit: 8_000),
            toolCallID: callID
        )
    }

    private func waitForDecision(id: UUID) async -> ApprovalDecision? {
        while !Task.isCancelled {
            if let decision = inbox.decision(for: id) {
                return decision
            }
            if !inbox.isPending(id) {
                return nil
            }
            do {
                try await Task.sleep(nanoseconds: approvalPollNanoseconds)
            } catch {
                return nil
            }
        }
        return nil
    }

    // MARK: - Request construction

    static func makeURLRequest(
        for request: ChatRequest,
        configuration: ProviderConfiguration
    ) throws -> URLRequest {
        try makeURLRequest(
            messages: messages(for: request),
            configuration: configuration,
            tools: [],
            conversationID: request.conversationID
        )
    }

    static func makeURLRequest(
        messages: [ChatCompletionMessage],
        configuration: ProviderConfiguration,
        tools: [ToolDefinition],
        conversationID: UUID? = nil
    ) throws -> URLRequest {
        guard let url = LLMConfigurationValidator.chatCompletionsURL(baseURL: configuration.baseURL) else {
            throw LLMClientError.invalidResponse
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 120
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        if let key = configuration.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            urlRequest.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        if configuration.provider == .openrouter {
            urlRequest.setValue("JobPilot", forHTTPHeaderField: "X-Title")
        }
        if configuration.provider == .opencode {
            // Go requires a stable session ID per conversation; Console uses it
            // for prompt caching. The provider docs recommend a custom UA too.
            urlRequest.setValue(
                (conversationID ?? UUID()).uuidString,
                forHTTPHeaderField: "x-opencode-session"
            )
        }

        let toolPayloads: [ChatCompletionTool] = tools.map { tool in
            ChatCompletionTool(
                type: "function",
                function: ChatCompletionTool.Function(
                    name: tool.name,
                    description: tool.description,
                    parameters: tool.parameters
                )
            )
        }
        let body = ChatCompletionRequest(
            model: configuration.model.trimmingCharacters(in: .whitespacesAndNewlines),
            messages: messages,
            stream: true,
            tools: toolPayloads.isEmpty ? nil : toolPayloads,
            toolChoice: toolPayloads.isEmpty ? nil : "auto"
        )
        urlRequest.httpBody = try JSONEncoder().encode(body)
        return urlRequest
    }

    static func messages(for request: ChatRequest) -> [ChatCompletionMessage] {
        messages(for: request, systemPrompt: systemPrompt)
    }

    static func messages(for request: ChatRequest, systemPrompt: String) -> [ChatCompletionMessage] {
        var result: [ChatCompletionMessage] = [
            ChatCompletionMessage(role: "system", content: systemPrompt)
        ]
        for message in request.history {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let role: String
            switch message.role {
            case .user: role = "user"
            case .assistant: role = "assistant"
            case .system: role = "system"
            }
            result.append(ChatCompletionMessage(role: role, content: message.text))
        }
        result.append(ChatCompletionMessage(role: "user", content: request.prompt))
        return result
    }

    // MARK: - Transport

    private struct PartialToolCall {
        var id: String = ""
        var name: String = ""
        var arguments: String = ""
    }

    private struct AssembledToolCall {
        let id: String
        let name: String
        let rawArguments: String
    }

    private struct RoundOutcome {
        let text: String
        let toolCalls: [AssembledToolCall]
    }

    private final class StreamState {
        var text = ""
        var partials: [Int: PartialToolCall] = [:]
        var sawDone = false

        func assembledToolCalls() -> [AssembledToolCall] {
            partials.keys.sorted().compactMap { index in
                guard let partial = partials[index] else { return nil }
                let cleanName = partial.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanArguments = partial.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanName.isEmpty || !cleanArguments.isEmpty else { return nil }
                let rawID = partial.id.trimmingCharacters(in: .whitespacesAndNewlines)
                let id = rawID.isEmpty ? "call_\(index)_\(UUID().uuidString.prefix(8))" : rawID
                return AssembledToolCall(
                    id: id,
                    name: cleanName,
                    rawArguments: cleanArguments.isEmpty ? "{}" : cleanArguments
                )
            }
        }
    }

    /// Consumes one model round and returns the text plus any assembled tool calls.
    private func performRound(
        urlRequest: URLRequest,
        configuration: ProviderConfiguration,
        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    ) async throws -> RoundOutcome {
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw LLMClientError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = try await Self.collect(bytes: bytes, limit: 32_768)
            let detail = APIErrorParser.message(from: body) ?? APIErrorParser.plainText(from: body)
            throw LLMClientError.http(status: http.statusCode, detail: detail)
        }

        let state = StreamState()
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if contentType.contains("text/event-stream") {
            try await consumeSSE(bytes: bytes, state: state, continuation: continuation)
        } else {
            // Some OpenAI-compatible servers ignore `stream: true` or return JSON
            // without a precise Content-Type. Accept both SSE and a single JSON body.
            let data = try await Self.collect(bytes: bytes, limit: 4_000_000)
            if let text = String(data: data, encoding: .utf8), Self.looksLikeSSE(text) {
                try consumeSSEText(text, state: state, continuation: continuation)
            } else {
                try consumeCompletionJSON(data, state: state, continuation: continuation)
            }
        }
        return RoundOutcome(text: state.text, toolCalls: state.assembledToolCalls())
    }

    /// Reads SSE straight from the raw byte stream and splits lines locally.
    ///
    /// `URLSession.AsyncBytes.lines` drops empty lines on some macOS versions,
    /// which would swallow the blank line that terminates every SSE event, so
    /// the parser would never flush its buffered `data:` payloads.
    private func consumeSSE(
        bytes: URLSession.AsyncBytes,
        state: StreamState,
        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    ) async throws {
        var parser = ChatStreamParser()
        var lineBytes: [UInt8] = []

        func process(_ line: String) throws -> Bool {
            try Task.checkCancellation()
            return try handle(parser.consume(line: line), state: state, continuation: continuation)
        }

        for try await byte in bytes {
            try Task.checkCancellation()
            if byte == 0x0A {
                if lineBytes.last == 0x0D { lineBytes.removeLast() }
                let line = String(decoding: lineBytes, as: UTF8.self)
                lineBytes.removeAll(keepingCapacity: true)
                if try process(line) { return }
            } else {
                lineBytes.append(byte)
            }
        }
        if !lineBytes.isEmpty {
            if lineBytes.last == 0x0D { lineBytes.removeLast() }
            let line = String(decoding: lineBytes, as: UTF8.self)
            if try process(line) { return }
        }
        _ = try handle(parser.finish(), state: state, continuation: continuation)
    }

    private func consumeSSEText(
        _ text: String,
        state: StreamState,
        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    ) throws {
        var parser = ChatStreamParser()
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
        for line in lines {
            try Task.checkCancellation()
            if try handle(parser.consume(line: String(line)), state: state, continuation: continuation) {
                return
            }
        }
        _ = try handle(parser.finish(), state: state, continuation: continuation)
    }

    private func consumeCompletionJSON(
        _ data: Data,
        state: StreamState,
        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    ) throws {
        let events = ChatStreamParser.events(fromCompletionData: data)
        guard !events.isEmpty else {
            throw LLMClientError.invalidResponse
        }
        _ = try handle(events, state: state, continuation: continuation)
    }

    /// Returns `true` when the stream signalled `[DONE]`.
    private func handle(
        _ events: [ChatStreamParser.Event],
        state: StreamState,
        continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    ) throws -> Bool {
        for event in events {
            switch event {
            case .text(let text):
                if !text.isEmpty {
                    state.text += text
                    continuation.yield(.textDelta(text))
                }
            case .toolCall(let delta):
                var partial = state.partials[delta.index] ?? PartialToolCall()
                if let id = delta.id, !id.isEmpty, partial.id.isEmpty {
                    partial.id = id
                }
                if let name = delta.name, !name.isEmpty, name != partial.name {
                    if partial.name.isEmpty {
                        partial.name = name
                    } else if !partial.name.hasSuffix(name) {
                        partial.name += name
                    }
                }
                if let arguments = delta.argumentsDelta, !arguments.isEmpty {
                    partial.arguments += arguments
                }
                state.partials[delta.index] = partial
            case .done:
                state.sawDone = true
                return true
            case .failure(let message):
                throw LLMClientError.streamError(message)
            }
        }
        return false
    }

    private static func collect(bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var data = Data()
        data.reserveCapacity(min(limit, 16_384))
        for try await byte in bytes {
            if data.count >= limit { break }
            data.append(byte)
        }
        return data
    }

    private static func looksLikeSSE(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("data:") || trimmed.hasPrefix("event:") || trimmed.hasPrefix(":") {
            return true
        }
        return trimmed.contains("\ndata:")
    }

    // MARK: - Error messages

    static func userMessage(for error: Error, configuration: ProviderConfiguration) -> String {
        let provider = configuration.provider
        let name = provider.displayName
        let key = configuration.apiKey

        if let clientError = error as? LLMClientError {
            switch clientError {
            case .invalidResponse:
                return "\(name) returned an unexpected response. Check the model and base URL in Settings → Providers."
            case .streamError(let detail):
                return "\(name) reported an error: \(redact(detail, secret: key))"
            case .http(let status, let rawDetail):
                // Providers often end their detail with a period; avoid ".."
                // when the sentence continues with our own guidance below.
                let detail = rawDetail.map { raw -> String in
                    var cleaned = redact(raw, secret: key).trimmingCharacters(in: .whitespacesAndNewlines)
                    while cleaned.hasSuffix(".") {
                        cleaned.removeLast()
                        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    return cleaned
                }
                let reason = detail.flatMap { $0.isEmpty ? nil : ": \($0)" } ?? ""
                switch status {
                case 401:
                    return "\(name) rejected the API key (401)\(reason). Check the key in Settings → Providers."
                case 403:
                    return "\(name) denied access (403)\(reason). Check your key, plan or model access in Settings → Providers."
                case 404:
                    return "\(name) returned 404\(reason). Check the model name and base URL in Settings → Providers."
                case 429:
                    return "\(name) rate-limited this request (429)\(reason). Free tiers have usage limits — wait a moment and Retry, or switch models."
                case 400, 422:
                    return "\(name) rejected the request (\(status))\(reason)."
                case 500...599:
                    return "\(name) is having trouble (HTTP \(status))\(reason). Try again shortly."
                default:
                    return "\(name) returned HTTP \(status)\(reason)."
                }
            }
        }

        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed,
                 .cannotConnectToHost, .internationalRoamingOff, .dataNotAllowed:
                return "Couldn't reach \(name). Check your internet connection and Retry."
            case .timedOut:
                return "\(name) took too long to respond. Check your connection, then Retry."
            case .badServerResponse, .cannotParseResponse:
                return "\(name) returned a response JobPilot couldn't read. Check the base URL in Settings → Providers."
            default:
                return "Couldn't reach \(name): \(redact(urlError.localizedDescription, secret: key))"
            }
        }

        return "Couldn't reach \(name): \(redact(error.localizedDescription, secret: key))"
    }

    static func redact(_ text: String, secret: String?) -> String {
        guard let secret = secret?.trimmingCharacters(in: .whitespacesAndNewlines), !secret.isEmpty else {
            return text
        }
        return text.replacingOccurrences(of: secret, with: "[redacted]")
    }
}

// MARK: - Approval inbox

/// Thread-safe pending-approval bookkeeping shared between a running live
/// stream (which waits for a decision) and `respondToApproval` (called from the
/// main actor).
private final class ApprovalInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Set<UUID> = []
    private var decisions: [UUID: ApprovalDecision] = [:]

    func register(_ id: UUID) {
        lock.lock()
        pending.insert(id)
        decisions.removeValue(forKey: id)
        lock.unlock()
    }

    func resolve(_ id: UUID, decision: ApprovalDecision) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard pending.contains(id), decisions[id] == nil else { return false }
        decisions[id] = decision
        return true
    }

    func finish(_ id: UUID) {
        lock.lock()
        pending.remove(id)
        decisions.removeValue(forKey: id)
        lock.unlock()
    }

    func decision(for id: UUID) -> ApprovalDecision? {
        lock.lock()
        defer { lock.unlock() }
        return decisions[id]
    }

    func isPending(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pending.contains(id)
    }
}

// MARK: - Wire types

struct ChatCompletionMessage: Codable, Equatable {
    let role: String
    let content: String?
    let toolCalls: [ChatCompletionToolCall]?
    let toolCallID: String?

    enum CodingKeys: String, CodingKey {
        case role, content
        case toolCalls = "tool_calls"
        case toolCallID = "tool_call_id"
    }

    init(
        role: String,
        content: String? = nil,
        toolCalls: [ChatCompletionToolCall]? = nil,
        toolCallID: String? = nil
    ) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        role = try container.decode(String.self, forKey: .role)
        content = try container.decodeIfPresent(String.self, forKey: .content)
        toolCalls = try container.decodeIfPresent([ChatCompletionToolCall].self, forKey: .toolCalls)
        toolCallID = try container.decodeIfPresent(String.self, forKey: .toolCallID)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        if let content = content {
            try container.encode(content, forKey: .content)
        } else {
            try container.encodeNil(forKey: .content)
        }
        try container.encodeIfPresent(toolCalls, forKey: .toolCalls)
        try container.encodeIfPresent(toolCallID, forKey: .toolCallID)
    }
}

struct ChatCompletionToolCall: Codable, Equatable {
    struct Function: Codable, Equatable {
        let name: String
        let arguments: String
    }
    let id: String
    let type: String
    let function: Function
}

private struct ChatCompletionTool: Codable, Equatable {
    struct Function: Codable, Equatable {
        let name: String
        let description: String
        let parameters: JSONValue
    }
    let type: String
    let function: Function
}

private struct ChatCompletionRequest: Encodable {
    let model: String
    let messages: [ChatCompletionMessage]
    let stream: Bool
    let tools: [ChatCompletionTool]?
    let toolChoice: String?

    enum CodingKeys: String, CodingKey {
        case model, messages, stream, tools
        case toolChoice = "tool_choice"
    }
}

/// Routes each run to the offline mock agent or the live OpenAI-compatible
/// client based on the provider selected at the moment the user sends.
final class RoutedChatService: ChatService, @unchecked Sendable {
    private let mock: ChatService
    private let live: LiveChatService
    private let configuration: @Sendable () -> ProviderConfiguration

    init(
        mock: ChatService,
        live: LiveChatService,
        configuration: @escaping @Sendable () -> ProviderConfiguration
    ) {
        self.mock = mock
        self.live = live
        self.configuration = configuration
    }

    nonisolated func streamReply(for request: ChatRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        let current = configuration()
        if current.provider == .mock {
            return mock.streamReply(for: request)
        }
        return live.streamReply(for: request, configuration: current)
    }

    func respondToApproval(id: UUID, decision: ApprovalDecision) async throws {
        if live.resolveApproval(id: id, decision: decision) {
            return
        }
        try await mock.respondToApproval(id: id, decision: decision)
    }
}
