import Foundation

enum MCPTransportError: LocalizedError, Equatable {
    case launchFailed(String)
    case timeout(method: String, seconds: Double)
    case closed(String)
    case rpc(code: Int, message: String)
    case transport(String)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .launchFailed(let detail):
            return "Couldn't launch the MCP server: \(detail)"
        case .timeout(let method, let seconds):
            let formatted = seconds == floor(seconds) ? String(Int(seconds)) : String(format: "%.1f", seconds)
            return "MCP server didn't answer \(method) within \(formatted)s."
        case .closed(let detail):
            return "MCP server closed the connection. \(detail)".trimmingCharacters(in: .whitespaces)
        case .rpc(let code, let message):
            return "MCP error \(code): \(message)"
        case .transport(let detail), .invalidResponse(let detail):
            return detail
        }
    }
}

/// Minimal JSON-RPC 2.0 transport over a server's stdin/stdout or Streamable
/// HTTP. Requests are matched by id; server notifications are ignored.
protocol MCPTransport: AnyObject, Sendable {
    func start() throws
    func request(method: String, params: JSONValue?, timeout: TimeInterval) async throws -> JSONValue
    func notify(method: String, params: JSONValue?) async throws
    func close()
}

// MARK: - stdio

/// Launches a local MCP server with `Process` and speaks newline-delimited
/// JSON-RPC over its stdin/stdout. stderr is drained into a bounded tail so a
/// noisy server can never block on a full pipe, and its last output is quoted
/// when the server exits unexpectedly.
final class MCPStdioTransport: MCPTransport, @unchecked Sendable {
    private struct Pending {
        let method: String
        let continuation: CheckedContinuation<JSONValue, Error>
    }

    private let command: String
    private let arguments: [String]
    private let environment: [String: String]
    private let projectRoot: URL?
    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.jobpilot.mcp.strio")
    private var nextID = 0
    private var pending: [Int: Pending] = [:]
    private var lineBuffer = Data()
    private var stderrTail = Data()
    private var started = false
    private var closed = false
    private var stderrDrained = false

    init(
        command: String,
        arguments: [String],
        environment: [String: String],
        projectRoot: URL?
    ) {
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.projectRoot = projectRoot
    }

    private var label: String {
        let suffix = arguments.isEmpty ? "" : " " + arguments.prefix(2).joined(separator: " ")
        return command + suffix
    }

    func start() throws {
        lock.lock()
        guard !started else { lock.unlock(); return }
        started = true
        lock.unlock()

        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [command] + arguments
        var merged = ProcessInfo.processInfo.environment
        for (key, value) in environment {
            merged[key] = value
        }
        process.environment = merged
        if let projectRoot = projectRoot {
            process.currentDirectoryURL = projectRoot
        }
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            lock.lock()
            started = false
            lock.unlock()
            throw MCPTransportError.launchFailed("\(label): \(error.localizedDescription)")
        }

        startStdoutReader()
        startStderrReader()
    }

    func request(method: String, params: JSONValue?, timeout: TimeInterval) async throws -> JSONValue {
        let id = allocateID()
        let payload: [String: JSONValue] = [
            "jsonrpc": "2.0",
            "id": .int(id),
            "method": .string(method),
            "params": params ?? .object([:])
        ]
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if closed {
                lock.unlock()
                continuation.resume(throwing: MCPTransportError.closed("Before sending \(method)."))
                return
            }
            pending[id] = Pending(method: method, continuation: continuation)
            lock.unlock()

            let timeoutWork = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                self.lock.lock()
                let removed = self.pending.removeValue(forKey: id)
                self.lock.unlock()
                if let removed = removed {
                    removed.continuation.resume(throwing: MCPTransportError.timeout(method: removed.method, seconds: timeout))
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutWork)

            do {
                try send(JSONValue.object(payload))
            } catch {
                lock.lock()
                let removed = pending.removeValue(forKey: id)
                lock.unlock()
                timeoutWork.cancel()
                removed?.continuation.resume(throwing: error)
            }
        }
    }

    func notify(method: String, params: JSONValue?) async throws {
        var payload: [String: JSONValue] = [
            "jsonrpc": "2.0",
            "method": .string(method)
        ]
        if let params = params { payload["params"] = params }
        try send(JSONValue.object(payload))
    }

    func close() {
        lock.lock()
        let wasStarted = started
        started = false
        closed = true
        let outstanding = pending
        pending.removeAll()
        lock.unlock()

        for (_, request) in outstanding {
            request.continuation.resume(throwing: MCPTransportError.closed("Stopped while waiting for \(request.method)."))
        }
        guard wasStarted else { return }
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe.fileHandleForWriting.close()
        try? stdoutPipe.fileHandleForReading.close()
        try? stderrPipe.fileHandleForReading.close()
        if process.isRunning {
            process.terminate()
        }
    }

    // MARK: I/O

    private func allocateID() -> Int {
        lock.lock()
        defer { lock.unlock() }
        nextID += 1
        return nextID
    }

    private func send(_ value: JSONValue) throws {
        let data = Data((value.jsonString() + "\n").utf8)
        lock.lock()
        let isClosed = closed
        lock.unlock()
        if isClosed {
            throw MCPTransportError.closed("The server is no longer running.")
        }
        do {
            try stdinPipe.fileHandleForWriting.write(contentsOf: data)
        } catch {
            throw MCPTransportError.closed("Couldn't write to \(label): \(error.localizedDescription)")
        }
    }

    private func startStdoutReader() {
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self = self else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                self.ioQueue.async { self.failAllPending() }
                return
            }
            self.ioQueue.async { self.ingest(data) }
        }
    }

    private func startStderrReader() {
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self = self else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                self.lock.lock()
                self.stderrDrained = true
                self.lock.unlock()
                return
            }
            self.lock.lock()
            self.stderrTail.append(data)
            if self.stderrTail.count > 4_000 {
                self.stderrTail = Data(self.stderrTail.suffix(4_000))
            }
            self.lock.unlock()
        }
    }

    private func ingest(_ data: Data) {
        var lines: [String] = []
        lock.lock()
        lineBuffer.append(data)
        while let newline = lineBuffer.firstIndex(of: 0x0A) {
            var lineData = Data(lineBuffer[..<newline])
            lineBuffer.removeSubrange(...newline)
            if lineData.last == 0x0D { lineData.removeLast() }
            if let line = String(data: lineData, encoding: .utf8) {
                lines.append(line)
            }
        }
        if lineBuffer.count > 8_000_000 {
            // A server printing one giant unterminated line is broken; drop it.
            lineBuffer.removeAll(keepingCapacity: false)
        }
        lock.unlock()
        for line in lines {
            handleLine(line)
        }
    }

    private func handleLine(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = JSONValue.parsed(trimmed),
              case .object(let object) = value else { return }
        // Server-initiated notifications or requests are not part of the
        // request/response flow JobPilot needs.
        guard object["method"] == nil else { return }
        guard let rawID = object["id"], let id = Self.integerID(rawID) else { return }

        lock.lock()
        let waiter = pending.removeValue(forKey: id)
        lock.unlock()
        guard let waiter = waiter else { return }

        if let rpcError = object["error"], !rpcError.isNull {
            let code = rpcError["code"]?.intValue ?? -1
            let message = rpcError["message"]?.stringValue ?? rpcError.jsonString()
            waiter.continuation.resume(throwing: MCPTransportError.rpc(code: code, message: message))
        } else {
            waiter.continuation.resume(returning: object["result"] ?? .null)
        }
    }

    private func failAllPending() {
        lock.lock()
        let outstanding = pending
        pending.removeAll()
        let waitForStderr = !stderrDrained
        lock.unlock()

        func detail() -> String {
            lock.lock()
            let tail = String(data: stderrTail, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            lock.unlock()
            return tail.isEmpty ? "" : " Last stderr: \(String(tail.suffix(300)))"
        }

        if outstanding.isEmpty { return }
        // Give stderr a brief moment to flush so the error carries the real cause.
        if waitForStderr {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self = self else { return }
                let suffix = detail()
                let message = MCPTransportError.closed("The server at \(self.label) exited.\(suffix)")
                for (_, waiter) in outstanding {
                    waiter.continuation.resume(throwing: message)
                }
            }
        } else {
            let suffix = detail()
            let message = MCPTransportError.closed("The server at \(label) exited.\(suffix)")
            for (_, waiter) in outstanding {
                waiter.continuation.resume(throwing: message)
            }
        }
    }

    private static func integerID(_ value: JSONValue) -> Int? {
        if let int = value.intValue { return int }
        if let string = value.stringValue { return Int(string) }
        return nil
    }
}

// MARK: - Streamable HTTP

/// POSTs JSON-RPC to an MCP endpoint. Accepts either a plain JSON response or
/// an SSE response (`text/event-stream`), and echoes any `Mcp-Session-Id`
/// header the server hands back on later requests.
final class MCPHTTPTransport: MCPTransport, @unchecked Sendable {
    private let url: URL
    private let headers: [String: String]
    private let session: URLSession
    private let lock = NSLock()
    private var nextID = 0
    private var sessionID: String?
    private var closed = false

    init(url: URL, headers: [String: String], session: URLSession? = nil) {
        self.url = url
        self.headers = headers
        self.session = session ?? MCPHTTPTransport.makeSession()
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 180
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    func start() throws {
        lock.lock()
        closed = false
        lock.unlock()
    }

    func request(method: String, params: JSONValue?, timeout: TimeInterval) async throws -> JSONValue {
        let id = allocateID()
        let payload: [String: JSONValue] = [
            "jsonrpc": "2.0",
            "id": .int(id),
            "method": .string(method),
            "params": params ?? .object([:])
        ]
        let (data, http) = try await post(payload: payload, timeout: timeout)
        guard (200..<300).contains(http.statusCode) else {
            let detail = Self.errorDetail(data: data)
            throw MCPTransportError.transport(
                "\(url.host ?? "MCP endpoint") returned HTTP \(http.statusCode) for \(method)\(detail.isEmpty ? "" : ": \(detail)")"
            )
        }
        let response: JSONValue
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if contentType.contains("text/event-stream") {
            response = try Self.responseFromSSE(data: data, id: id)
        } else {
            response = try Self.responseFromJSON(data: data, id: id, method: method)
        }
        if let rpcError = response["error"], !rpcError.isNull {
            let code = rpcError["code"]?.intValue ?? -1
            let message = rpcError["message"]?.stringValue ?? rpcError.jsonString()
            throw MCPTransportError.rpc(code: code, message: message)
        }
        return response["result"] ?? .null
    }

    func notify(method: String, params: JSONValue?) async throws {
        var payload: [String: JSONValue] = [
            "jsonrpc": "2.0",
            "method": .string(method)
        ]
        if let params = params { payload["params"] = params }
        let (data, http) = try await post(payload: payload, timeout: 15)
        guard (200..<300).contains(http.statusCode) else {
            let detail = Self.errorDetail(data: data)
            throw MCPTransportError.transport(
                "\(url.host ?? "MCP endpoint") returned HTTP \(http.statusCode) for \(method)\(detail.isEmpty ? "" : ": \(detail)")"
            )
        }
    }

    func close() {
        lock.lock()
        closed = true
        lock.unlock()
    }

    private func allocateID() -> Int {
        lock.lock()
        defer { lock.unlock() }
        nextID += 1
        return nextID
    }

    private func post(payload: [String: JSONValue], timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(JobBoardClient.userAgent, forHTTPHeaderField: "User-Agent")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let currentSession = currentMcpSessionID() {
            request.setValue(currentSession, forHTTPHeaderField: "Mcp-Session-Id")
        }
        request.httpBody = Data(JSONValue.object(payload).jsonString().utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw MCPTransportError.timeout(method: payload["method"]?.stringValue ?? "request", seconds: timeout)
        } catch {
            throw MCPTransportError.transport("Couldn't reach \(url.absoluteString): \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw MCPTransportError.invalidResponse("\(url.absoluteString) returned a non-HTTP response.")
        }
        if let newSession = http.value(forHTTPHeaderField: "Mcp-Session-Id"),
           !newSession.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updateMcpSessionID(newSession)
        }
        return (data, http)
    }

    private func currentMcpSessionID() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return sessionID
    }

    private func updateMcpSessionID(_ value: String) {
        lock.lock()
        sessionID = value
        lock.unlock()
    }

    // MARK: Response parsing

    private static func responseFromJSON(data: Data, id: Int, method: String) throws -> JSONValue {
        guard let value = JSONValue.parsed(String(data: data, encoding: .utf8) ?? ""),
              case .object(let object) = value else {
            throw MCPTransportError.invalidResponse("\(method) returned a response that isn't JSON.")
        }
        // Batch responses: find the matching id.
        if case .array(let batch)? = object["__batch__"] {
            if let match = batch.first(where: { matches(id: $0["id"], expected: id) }) {
                return match
            }
        }
        if let items = value.arrayValue {
            if let match = items.first(where: { matches(id: $0["id"], expected: id) }) {
                return match
            }
            throw MCPTransportError.invalidResponse("\(method) response didn't include id \(id).")
        }
        return value
    }

    private static func responseFromSSE(data: Data, id: Int) throws -> JSONValue {
        let text = String(data: data, encoding: .utf8) ?? ""
        var dataLines: [String] = []
        var payloads: [String] = []

        func flush() {
            guard !dataLines.isEmpty else { return }
            payloads.append(dataLines.joined(separator: "\n"))
            dataLines.removeAll()
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.isEmpty {
                flush()
            } else if line.hasPrefix("data:") {
                var value = String(line.dropFirst(5))
                if value.hasPrefix(" ") { value.removeFirst() }
                dataLines.append(value)
            }
            // event:, id:, retry: and comments are not needed for matching.
        }
        flush()

        for payload in payloads {
            let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let value = JSONValue.parsed(trimmed) else { continue }
            if let items = value.arrayValue {
                if let match = items.first(where: { matches(id: $0["id"], expected: id) }) {
                    return match
                }
                continue
            }
            guard value["method"] == nil else { continue }
            if matches(id: value["id"], expected: id) {
                return value
            }
        }
        throw MCPTransportError.invalidResponse("The MCP endpoint's event stream didn't include a response for id \(id).")
    }

    private static func matches(id value: JSONValue?, expected: Int) -> Bool {
        guard let value = value else { return false }
        if let int = value.intValue { return int == expected }
        if let string = value.stringValue { return Int(string) == expected }
        return false
    }

    private static func errorDetail(data: Data) -> String {
        guard let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return "" }
        if let message = APIErrorParser.message(from: data) {
            return String(message.prefix(200))
        }
        return String(APIErrorParser.sanitize(text, limit: 200))
    }
}
