import Foundation

// MARK: - Remote tool model

struct MCPToolAnnotations: Equatable, Sendable {
    let readOnlyHint: Bool?
    let destructiveHint: Bool?
    let idempotentHint: Bool?
    let openWorldHint: Bool?
}

struct MCPRemoteTool: Equatable, Sendable {
    let name: String
    let title: String?
    let description: String
    let inputSchema: JSONValue
    let annotations: MCPToolAnnotations
}

struct MCPToolCallOutput: Equatable, Sendable {
    let text: String
    let isError: Bool
    let raw: JSONValue
}

/// One MCP client per configured server. Serially connects, performs the
/// initialize handshake, lists tools (following pagination cursors) and calls
/// tools on demand.
actor MCPClient {
    let configuration: MCPServerConfiguration
    private let projectRoot: URL?
    private let session: URLSession?
    private var transport: MCPTransport?
    private var cachedTools: [MCPRemoteTool] = []
    private var connected = false
    private var serverLabel: String?

    init(
        configuration: MCPServerConfiguration,
        projectRoot: URL?,
        session: URLSession? = nil
    ) {
        self.configuration = configuration
        self.projectRoot = projectRoot
        self.session = session
    }

    private func makeTransport() -> MCPTransport {
        switch configuration.transport {
        case .stdio(let command, let arguments, let environment):
            return MCPStdioTransport(
                command: command,
                arguments: arguments,
                environment: environment,
                projectRoot: projectRoot
            )
        case .http(let url, let headers):
            return MCPHTTPTransport(url: url, headers: headers, session: session)
        }
    }

    func connect() async throws {
        guard !connected else { return }
        let transport = makeTransport()
        self.transport = transport
        do {
            try transport.start()
            let initResult = try await transport.request(
                method: "initialize",
                params: [
                    "protocolVersion": "2024-11-05",
                    "capabilities": [:],
                    "clientInfo": [
                        "name": "JobPilot",
                        "version": "0.3.0"
                    ]
                ],
                timeout: 20
            )
            if let name = initResult["serverInfo"]?["name"]?.stringValue, !name.isEmpty {
                serverLabel = name
            }
            try await transport.notify(method: "notifications/initialized", params: nil)
            cachedTools = try await fetchTools(using: transport)
            connected = true
        } catch {
            transport.close()
            self.transport = nil
            cachedTools = []
            throw error
        }
    }

    func tools() throws -> [MCPRemoteTool] {
        guard connected, let transport = transport else {
            throw MCPTransportError.closed("Not connected.")
        }
        _ = transport
        return cachedTools
    }

    func disconnect() {
        transport?.close()
        transport = nil
        connected = false
        cachedTools = []
    }

    func callTool(name: String, arguments: [String: JSONValue]) async throws -> MCPToolCallOutput {
        guard connected, let transport = transport else {
            throw MCPTransportError.closed("Not connected.")
        }
        let result = try await transport.request(
            method: "tools/call",
            params: [
                "name": .string(name),
                "arguments": .object(arguments)
            ],
            timeout: 75
        )
        let isError = result["isError"]?.boolValue ?? false
        var pieces: [String] = []
        if let content = result["content"]?.arrayValue {
            for item in content {
                switch item["type"]?.stringValue {
                case "text":
                    if let text = item["text"]?.stringValue { pieces.append(text) }
                case "image":
                    pieces.append("[image content: \(item["mimeType"]?.stringValue ?? "image")]")
                case "resource":
                    if let text = item["resource"]?["text"]?.stringValue {
                        pieces.append(text)
                    } else {
                        pieces.append("[embedded resource: \(item["resource"]?["uri"]?.stringValue ?? "resource")]")
                    }
                case "resource_link":
                    if let uri = item["uri"]?.stringValue {
                        pieces.append("[resource link: \(uri)]")
                    }
                default:
                    if let text = item["text"]?.stringValue {
                        pieces.append(text)
                    }
                }
            }
        }
        if pieces.isEmpty {
            if let structured = result["structuredContent"], !structured.isNull {
                pieces.append(structured.jsonString())
            } else if let content = result["content"], !content.isNull {
                pieces.append(content.jsonString())
            } else {
                pieces.append(result.isNull ? "" : result.jsonString())
            }
        }
        let text = pieces.joined(separator: "\n")
        return MCPToolCallOutput(text: text, isError: isError, raw: result)
    }

    // MARK: tools/list

    private func fetchTools(using transport: MCPTransport) async throws -> [MCPRemoteTool] {
        var collected: [MCPRemoteTool] = []
        var cursor: String?
        var pages = 0
        repeat {
            var params: [String: JSONValue] = [:]
            if let cursor = cursor { params["cursor"] = .string(cursor) }
            let result = try await transport.request(
                method: "tools/list",
                params: params.isEmpty ? nil : .object(params),
                timeout: 20
            )
            for raw in result["tools"]?.arrayValue ?? [] {
                if let tool = Self.parseTool(raw) {
                    collected.append(tool)
                }
            }
            cursor = result["nextCursor"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            pages += 1
        } while cursor != nil && pages < 10
        // Keep names stable and unique even if a server repeats an entry.
        var seen: Set<String> = []
        return collected.filter { seen.insert($0.name).inserted }
    }

    static func parseTool(_ raw: JSONValue) -> MCPRemoteTool? {
        guard let name = raw["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        let description = raw["description"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = raw["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let schema = raw["inputSchema"] ?? raw["input_schema"] ?? .object([
            "type": "object",
            "properties": .object([:])
        ])
        let annotationsValue = raw["annotations"]
        func hint(_ key: String) -> Bool? {
            annotationsValue?[key]?.boolValue ?? raw[key]?.boolValue
        }
        let annotations = MCPToolAnnotations(
            readOnlyHint: hint("readOnlyHint"),
            destructiveHint: hint("destructiveHint"),
            idempotentHint: hint("idempotentHint"),
            openWorldHint: hint("openWorldHint")
        )
        return MCPRemoteTool(
            name: name,
            title: title,
            description: description,
            inputSchema: schema,
            annotations: annotations
        )
    }
}

// MARK: - Policy classification

enum MCPToolPolicy {
    private static let writeWords: Set<String> = [
        "write", "create", "update", "delete", "remove", "drop", "insert", "upsert",
        "post", "put", "patch", "send", "submit", "execute", "exec", "run", "shell",
        "command", "apply", "deploy", "upload", "publish", "merge", "close", "reopen",
        "archive", "pay", "transfer", "invite", "grant", "revoke", "set", "add", "edit",
        "modify", "comment", "reply", "message", "email", "share", "move", "rename",
        "copy", "schedule", "cancel", "trigger", "start", "stop", "restart", "kill",
        "reset", "save", "store", "commit", "push", "enable", "disable", "assign",
        "label", "approve", "reject", "checkout", "purchase", "buy", "book", "follow",
        "unfollow", "star", "unstar", "like", "unlike", "mark", "unwatch", "lock",
        "unlock", "pin", "unpin", "fork", "sync", "import", "install", "uninstall",
        "configure", "provision", "scale", "terminate", "launch", "overwrite", "wipe",
        "truncate", "destroy", "mutate", "modify"
    ]

    private static let highRiskWords: Set<String> = [
        "delete", "remove", "destroy", "drop", "wipe", "truncate", "overwrite",
        "execute", "exec", "shell", "command", "run", "submit", "send", "pay",
        "transfer", "deploy", "terminate", "kill", "purchase", "buy", "revoke",
        "grant", "restart", "stop", "cancel", "close", "merge", "reset", "push",
        "launch", "apply"
    ]

    /// Splits snake_case, kebab-case and camelCase tool names into lowercase words.
    static func words(in name: String) -> [String] {
        var words: [String] = []
        var current = ""
        for character in name {
            if character == "_" || character == "-" || character == " " || character == "." || character == "/" {
                if !current.isEmpty { words.append(current.lowercased()); current = "" }
                continue
            }
            if character.isUppercase {
                if !current.isEmpty {
                    // `getHTTPStatus` keeps acronym runs together as one word.
                    if let last = current.last, !last.isUppercase {
                        words.append(current.lowercased())
                        current = ""
                    }
                }
                current.append(character)
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { words.append(current.lowercased()) }
        return words
    }

    struct Classification: Equatable, Sendable {
        let risk: ToolRisk
        let requiresApproval: Bool
        let readOnly: Bool
        let summary: String?
    }

    static func classify(server: String, tool: MCPRemoteTool) -> Classification {
        let tokens = Set(words(in: tool.name))
        let looksLikeWrite = !tokens.isDisjoint(with: writeWords)
        let looksHighRisk = !tokens.isDisjoint(with: highRiskWords)
            || tool.annotations.destructiveHint == true
        let claimedReadOnly = tool.annotations.readOnlyHint == true
        let readOnly = claimedReadOnly && !looksLikeWrite && tool.annotations.destructiveHint != true
        if readOnly {
            return Classification(risk: .low, requiresApproval: false, readOnly: true, summary: nil)
        }
        let risk: ToolRisk = looksHighRisk ? .high : .medium
        let reason: String
        if claimedReadOnly && looksLikeWrite {
            reason = "its name suggests it changes data even though the server marks it read-only"
        } else if tool.annotations.destructiveHint == true {
            reason = "the server marks it destructive"
        } else {
            reason = "the server doesn't mark it read-only"
        }
        return Classification(
            risk: risk,
            requiresApproval: true,
            readOnly: false,
            summary: "Run MCP tool “\(tool.name)” on server “\(server)” — \(reason). Approve once to allow this call."
        )
    }

    /// Stable, provider-safe function name: `mcp__<server>__<tool>`, restricted
    /// to `[A-Za-z0-9_-]` and at most 64 characters.
    static func exposedName(server: String, tool: String) -> String {
        let prefix = "mcp__\(sanitizeComponent(server))__"
        let remaining = max(1, 64 - prefix.count)
        let sanitizedTool = sanitizeComponent(tool)
        let suffix = sanitizedTool.count > remaining ? String(sanitizedTool.prefix(remaining)) : sanitizedTool
        return String((prefix + suffix).prefix(64))
    }

    static func sanitizeComponent(_ raw: String) -> String {
        let mapped = raw.map { character -> Character in
            if character.isASCII, character.isLetter || character.isNumber || character == "_" || character == "-" {
                return character
            }
            return "_"
        }
        let result = String(mapped)
        return result.isEmpty ? "tool" : result
    }
}

// MARK: - Manager

struct MCPToolSummary: Equatable, Sendable {
    let exposedName: String
    let remoteName: String
    let description: String
    let risk: ToolRisk
    let requiresApproval: Bool
    let readOnly: Bool
}

struct MCPServerStatus: Equatable, Sendable, Identifiable {
    enum State: Equatable, Sendable {
        case connected
        case failed(String)
        case disabled
        case notConnected
    }

    let name: String
    let transportLabel: String
    let state: State
    let tools: [MCPToolSummary]
    let serverLabel: String?

    var id: String { name }

    var toolCount: Int { tools.count }
}

/// Owns all configured MCP servers, connects lazily on first use and exposes
/// their tools through `ToolRuntime`. A failed server never blocks others.
actor MCPManager {
    private struct Exposed {
        let server: String
        let remoteName: String
        let definition: ToolDefinition
        let summary: MCPToolSummary
    }

    private let configurations: [MCPServerConfiguration]
    private let projectRoot: URL?
    private let session: URLSession?
    private let loadError: String?
    private let sourcePath: String?
    private var clients: [String: MCPClient] = [:]
    private var failures: [String: String] = [:]
    private var exposed: [String: Exposed] = [:]
    private var exposedOrder: [String] = []
    private var loadedOnce = false
    private var loadTask: Task<Void, Never>?

    init(
        configurations: [MCPServerConfiguration],
        projectRoot: URL?,
        session: URLSession? = nil,
        loadError: String? = nil,
        sourcePath: String? = nil
    ) {
        self.configurations = configurations
        self.projectRoot = projectRoot
        self.session = session
        self.loadError = loadError
        self.sourcePath = sourcePath
    }

    private func ensureLoaded() async {
        if loadedOnce { return }
        if let task = loadTask {
            await task.value
            return
        }
        let task = Task { await self.performLoad() }
        loadTask = task
        await task.value
        loadTask = nil
    }

    private func performLoad() async {
        guard !loadedOnce else { return }
        for configuration in configurations where configuration.enabled {
            let client = MCPClient(
                configuration: configuration,
                projectRoot: projectRoot,
                session: session
            )
            do {
                try await client.connect()
                let remoteTools = try await client.tools()
                clients[configuration.name] = client
                failures.removeValue(forKey: configuration.name)
                for remote in remoteTools {
                    let exposedName = uniqueExposedName(
                        base: MCPToolPolicy.exposedName(server: configuration.name, tool: remote.name)
                    )
                    let policy = MCPToolPolicy.classify(server: configuration.name, tool: remote)
                    let title = (remote.title?.isEmpty == false ? remote.title! : remote.name)
                    let description = remote.description.isEmpty
                        ? "MCP tool “\(remote.name)” from server “\(configuration.name)”."
                        : "\(remote.description) (MCP server: \(configuration.name))"
                    let schema: JSONValue
                    if case .object = remote.inputSchema {
                        schema = remote.inputSchema
                    } else {
                        schema = .object([
                            "type": "object",
                            "properties": .object([:])
                        ])
                    }
                    let definition = ToolDefinition(
                        name: exposedName,
                        title: title,
                        description: description,
                        parameters: schema,
                        risk: policy.risk,
                        requiresApproval: policy.requiresApproval,
                        source: .mcp(server: configuration.name),
                        approvalSummary: policy.summary
                    )
                    exposed[exposedName] = Exposed(
                        server: configuration.name,
                        remoteName: remote.name,
                        definition: definition,
                        summary: MCPToolSummary(
                            exposedName: exposedName,
                            remoteName: remote.name,
                            description: description,
                            risk: policy.risk,
                            requiresApproval: policy.requiresApproval,
                            readOnly: policy.readOnly
                        )
                    )
                    exposedOrder.append(exposedName)
                }
            } catch {
                await client.disconnect()
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                failures[configuration.name] = message
            }
        }
        loadedOnce = true
    }

    private func uniqueExposedName(base: String) -> String {
        guard exposed[base] != nil else { return base }
        var suffix = 2
        while true {
            let tail = "_\(suffix)"
            let stem = String(base.prefix(max(1, 64 - tail.count)))
            let candidate = stem + tail
            if exposed[candidate] == nil { return candidate }
            suffix += 1
        }
    }

    func toolDefinitions() async -> [ToolDefinition] {
        await ensureLoaded()
        return exposedOrder.compactMap { exposed[$0]?.definition }
    }

    func callTool(exposedName: String, arguments: [String: JSONValue]) async throws -> ToolExecutionResult {
        await ensureLoaded()
        guard let entry = exposed[exposedName], let client = clients[entry.server] else {
            if let failure = failures.values.first {
                throw ToolExecutionError.notConfigured("MCP tool “\(exposedName)” isn't available: \(failure)")
            }
            throw ToolExecutionError.unknownTool(exposedName)
        }
        do {
            let output = try await client.callTool(name: entry.remoteName, arguments: arguments)
            if output.isError {
                let message = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
                throw ToolExecutionError.failed(
                    message.isEmpty
                        ? "MCP tool “\(entry.remoteName)” reported an error."
                        : "MCP tool “\(entry.remoteName)” reported an error: \(message)"
                )
            }
            let trimmed = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let content: String
            if let parsed = JSONValue.parsed(trimmed), case .object = parsed {
                content = parsed.jsonString()
            } else {
                let wrapped: JSONValue = [
                    "server": .string(entry.server),
                    "tool": .string(entry.remoteName),
                    "text": .string(output.text)
                ]
                content = wrapped.jsonString()
            }
            let summarySource = trimmed.isEmpty ? "completed with no output" : Self.oneLine(trimmed, limit: 160)
            return ToolExecutionResult(
                summary: "MCP \(entry.server)/\(entry.remoteName): \(summarySource)",
                modelContent: ToolArgumentParsing.capped(content, limit: 24_000)
            )
        } catch let error as ToolExecutionError {
            throw error
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            throw ToolExecutionError.failed("MCP tool “\(entry.remoteName)” failed: \(message)")
        }
    }

    func refresh() async {
        for client in clients.values {
            await client.disconnect()
        }
        clients.removeAll()
        failures.removeAll()
        exposed.removeAll()
        exposedOrder.removeAll()
        loadedOnce = false
        loadTask = nil
        await ensureLoaded()
    }

    func statuses() async -> [MCPServerStatus] {
        await ensureLoaded()
        var result: [MCPServerStatus] = []
        for configuration in configurations {
            let tools = exposedOrder.compactMap { name -> MCPToolSummary? in
                guard let entry = exposed[name], entry.server == configuration.name else { return nil }
                return entry.summary
            }
            let state: MCPServerStatus.State
            if !configuration.enabled {
                state = .disabled
            } else if let failure = failures[configuration.name] {
                state = .failed(failure)
            } else if clients[configuration.name] != nil {
                state = .connected
            } else {
                state = .notConnected
            }
            result.append(MCPServerStatus(
                name: configuration.name,
                transportLabel: configuration.transportLabel,
                state: state,
                tools: tools,
                serverLabel: nil
            ))
        }
        return result
    }

    /// Disconnects every server and forgets cached tools (used on refresh and
    /// by tests to stop child processes).
    func shutdown() async {
        for client in clients.values {
            await client.disconnect()
        }
        clients.removeAll()
        failures.removeAll()
        exposed.removeAll()
        exposedOrder.removeAll()
        loadedOnce = false
        loadTask = nil
    }

    func configSourcePath() -> String? { sourcePath }

    func configLoadError() -> String? { loadError }

    private static func oneLine(_ text: String, limit: Int) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return collapsed.count > limit ? String(collapsed.prefix(limit)) + "…" : collapsed
    }
}
