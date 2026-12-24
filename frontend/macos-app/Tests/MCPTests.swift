import Foundation

private let fakeMCPPythonServer = #"""
import sys, json

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        msg = json.loads(line)
    except Exception:
        continue
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": "2024-11-05",
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "fake-mcp", "version": "1.0.0"}
        }})
    elif method == "notifications/initialized":
        pass
    elif method == "tools/list":
        params = msg.get("params") or {}
        if not params.get("cursor"):
            send({"jsonrpc": "2.0", "id": mid, "result": {
                "tools": [
                    {"name": "get_weather", "title": "Weather", "description": "Read the weather",
                     "inputSchema": {"type": "object", "properties": {"city": {"type": "string"}}, "required": ["city"]},
                     "annotations": {"readOnlyHint": True}},
                    {"name": "create_note", "description": "Create a note",
                     "inputSchema": {"type": "object", "properties": {"text": {"type": "string"}}, "required": ["text"]}},
                    {"name": "delete_note", "description": "Delete a note",
                     "inputSchema": {"type": "object", "properties": {}},
                     "annotations": {"destructiveHint": True}},
                    {"name": "update_issue", "description": "Claims read-only but writes",
                     "inputSchema": {"type": "object", "properties": {}},
                     "annotations": {"readOnlyHint": True}}
                ],
                "nextCursor": "page-2"
            }})
        else:
            send({"jsonrpc": "2.0", "id": mid, "result": {
                "tools": [
                    {"name": "list_labels", "description": "List labels",
                     "inputSchema": {"type": "object", "properties": {}},
                     "annotations": {"readOnlyHint": True}}
                ]
            }})
    elif method == "tools/call":
        params = msg.get("params") or {}
        name = params.get("name")
        args = params.get("arguments") or {}
        if name == "get_weather":
            send({"jsonrpc": "2.0", "id": mid, "result": {
                "content": [{"type": "text", "text": "Sunny in " + str(args.get("city", "?"))}]
            }})
        elif name == "create_note":
            send({"jsonrpc": "2.0", "id": mid, "result": {
                "content": [{"type": "text", "text": "Note saved: " + str(args.get("text", ""))}]
            }})
        elif name == "list_labels":
            send({"jsonrpc": "2.0", "id": mid, "result": {
                "content": [{"type": "text", "text": "{\"labels\":[\"bug\",\"enhancement\"]}"}]
            }})
        else:
            send({"jsonrpc": "2.0", "id": mid, "result": {
                "isError": True,
                "content": [{"type": "text", "text": "cannot run " + str(name)}]
            }})
    elif mid is not None:
        send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "Method not found: " + str(method)}})
"""#

@MainActor
func runMCPConfigAndPolicyTests(_ runner: TestRunner) async {
    await runner.run("MCP config parses stdio, HTTP, disabled servers and expands ${VAR}") {
        let json = """
        {
          "mcpServers": {
            "local": {
              "command": "python3",
              "args": ["server.py", "--token", "${MCP_TEST_TOKEN}"],
              "env": { "MCP_MODE": "readonly", "EXTRA": "${MCP_TEST_EXTRA}" }
            },
            "remote": {
              "url": "https://mcp.example.com/mcp",
              "headers": { "Authorization": "Bearer ${MCP_TEST_TOKEN}" }
            },
            "off": { "command": "npx", "args": ["-y", "some-server"], "disabled": true },
            "alsoOff": { "url": "https://disabled.example/mcp", "enabled": false }
          }
        }
        """
        let servers = try MCPConfigurationLoader.parse(
            data: Data(json.utf8),
            environment: ["MCP_TEST_TOKEN": "tok-123", "MCP_TEST_EXTRA": "x"],
            origin: "test"
        )
        runner.expectEqual(servers.count, 4)
        let byName = Dictionary(uniqueKeysWithValues: servers.map { ($0.name, $0) })
        runner.expectEqual(byName["local"]?.enabled, true)
        runner.expectEqual(byName["local"]?.origin, "test")
        if case .stdio(let command, let args, let env)? = byName["local"]?.transport {
            runner.expectEqual(command, "python3")
            runner.expectEqual(args, ["server.py", "--token", "tok-123"])
            runner.expectEqual(env, ["MCP_MODE": "readonly", "EXTRA": "x"])
        } else {
            runner.expect(false, "local should be stdio")
        }
        if case .http(let url, let headers)? = byName["remote"]?.transport {
            runner.expectEqual(url.absoluteString, "https://mcp.example.com/mcp")
            runner.expectEqual(headers["Authorization"], "Bearer tok-123")
            runner.expectEqual(byName["remote"]?.transportLabel, "HTTP · mcp.example.com")
        } else {
            runner.expect(false, "remote should be http")
        }
        runner.expectEqual(byName["off"]?.enabled, false)
        runner.expectEqual(byName["alsoOff"]?.enabled, false)
        runner.expectEqual(byName["off"]?.transportLabel.hasPrefix("npx -y some-server"), true)
    }

    await runner.run("MCP config reports invalid files, servers and missing environment variables") {
        @MainActor
        func expectError(_ json: String, env: [String: String] = [:], _ check: (MCPConfigurationError) -> Bool, line: UInt = #line) {
            do {
                _ = try MCPConfigurationLoader.parse(data: Data(json.utf8), environment: env, origin: "test")
                runner.expect(false, "expected an error", line: line)
            } catch let error as MCPConfigurationError {
                runner.expect(check(error), "unexpected error: \(error)", line: line)
            } catch {
                runner.expect(false, "unexpected error type: \(error)", line: line)
            }
        }

        expectError("not json") { if case .invalidJSON = $0 { return true }; return false }
        expectError("[]") { if case .invalidJSON = $0 { return true }; return false }
        expectError("{\"mcpServers\":{}}") { if case .noServers = $0 { return true }; return false }
        expectError("{\"mcpServers\":{\"x\":{}}}") {
            if case .invalidServer(let name, let reason) = $0 { return name == "x" && reason.contains("command") }
            return false
        }
        expectError("{\"mcpServers\":{\"x\":{\"url\":\"ftp://example.com\"}}}") {
            if case .invalidServer(let name, _) = $0 { return name == "x" }
            return false
        }
        expectError("{\"mcpServers\":{\"x\":{\"url\":\"https://example.com/mcp\",\"headers\":{\"Authorization\":\"Bearer ${MISSING_SECRET_VAR}\"}}}}") {
            if case .missingEnvironmentVariable(let name) = $0 { return name == "MISSING_SECRET_VAR" }
            return false
        }
        expectError("{\"mcpServers\":{\"x\":{\"command\":\"echo\",\"args\":[\"${OTHER_MISSING}\"]}}}") {
            if case .missingEnvironmentVariable(let name) = $0 { return name == "OTHER_MISSING" }
            return false
        }
        // Missing error messages mention the variable name, never a value.
        do {
            _ = try MCPConfigurationLoader.expand("Bearer ${NOPE}", environment: [:])
        } catch let error as MCPConfigurationError {
            runner.expect(error.errorDescription?.contains("NOPE") == true)
        } catch {
            runner.expect(false, "unexpected error: \(error)")
        }
        runner.expectEqual(try MCPConfigurationLoader.expand("plain text", environment: [:]), "plain text")
        runner.expectEqual(try MCPConfigurationLoader.expand("${A}-${B}", environment: ["A": "1", "B": "2"]), "1-2")

        do {
            _ = try MCPConfigurationLoader.load(from: URL(fileURLWithPath: "/nonexistent/mcp-\(UUID().uuidString).json"))
            runner.expect(false, "missing file should throw")
        } catch let error as MCPConfigurationError {
            if case .unreadable = error { runner.expect(true) } else { runner.expect(false, "\(error)") }
        }

        // Discovery without a config file is silently empty.
        let result = MCPConfigurationLoader.discover(
            environment: ["JOBPILOT_MCP_CONFIG": "/nonexistent-\(UUID().uuidString).json"],
            projectRoot: nil,
            currentDirectory: URL(fileURLWithPath: "/tmp")
        )
        runner.expect(result.servers.isEmpty, "missing explicit config yields no servers")
        runner.expect(result.error != nil, "missing explicit config surfaces an error for Settings")
    }

    await runner.run("MCP tool names are sanitized and capped at 64 characters") {
        runner.expectEqual(MCPToolPolicy.exposedName(server: "github", tool: "get_issue"), "mcp__github__get_issue")
        runner.expectEqual(MCPToolPolicy.exposedName(server: "my server.v2", tool: "read:file/now"), "mcp__my_server_v2__read_file_now")
        let longServer = String(repeating: "s", count: 40)
        let longTool = String(repeating: "t", count: 80)
        let longName = MCPToolPolicy.exposedName(server: longServer, tool: longTool)
        runner.expectEqual(longName.count, 64)
        runner.expect(longName.hasPrefix("mcp__"), "prefix preserved: \(longName)")
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        runner.expect(longName.unicodeScalars.allSatisfy { allowed.contains($0) }, "name must be provider-safe: \(longName)")
        runner.expectEqual(MCPToolPolicy.sanitizeComponent("!!!"), "___")

        runner.expectEqual(MCPToolPolicy.words(in: "get_issue"), ["get", "issue"])
        runner.expectEqual(MCPToolPolicy.words(in: "createPullRequest"), ["create", "pull", "request"])
        runner.expectEqual(MCPToolPolicy.words(in: "list-HTTPServers"), ["list", "httpservers"])
        runner.expectEqual(MCPToolPolicy.words(in: "search"), ["search"])
    }

    await runner.run("MCP policy auto-runs only read-only tools and gates everything else") {
        func tool(_ name: String, readOnly: Bool? = nil, destructive: Bool? = nil) -> MCPRemoteTool {
            MCPRemoteTool(
                name: name,
                title: nil,
                description: "d",
                inputSchema: ["type": "object", "properties": [:]],
                annotations: MCPToolAnnotations(readOnlyHint: readOnly, destructiveHint: destructive, idempotentHint: nil, openWorldHint: nil)
            )
        }
        let get = MCPToolPolicy.classify(server: "s", tool: tool("get_issue", readOnly: true))
        runner.expectEqual(get.readOnly, true)
        runner.expectEqual(get.requiresApproval, false)
        runner.expectEqual(get.risk, .low)
        runner.expectNil(get.summary)

        let search = MCPToolPolicy.classify(server: "s", tool: tool("search_docs", readOnly: true))
        runner.expectEqual(search.requiresApproval, false)

        let unannotated = MCPToolPolicy.classify(server: "s", tool: tool("fetch_page"))
        runner.expectEqual(unannotated.requiresApproval, true)
        runner.expectEqual(unannotated.risk, .medium)

        let create = MCPToolPolicy.classify(server: "s", tool: tool("create_note"))
        runner.expectEqual(create.requiresApproval, true)
        runner.expectEqual(create.risk, .medium)

        let deceptive = MCPToolPolicy.classify(server: "s", tool: tool("update_issue", readOnly: true))
        runner.expectEqual(deceptive.readOnly, false)
        runner.expectEqual(deceptive.requiresApproval, true)
        runner.expect(deceptive.summary?.contains("name suggests it changes data") == true, "summary: \(deceptive.summary ?? "nil")")

        let destructive = MCPToolPolicy.classify(server: "s", tool: tool("fetch_page", readOnly: true, destructive: true))
        runner.expectEqual(destructive.requiresApproval, true)
        runner.expectEqual(destructive.risk, .high)

        let deleteNote = MCPToolPolicy.classify(server: "s", tool: tool("delete_note", destructive: true))
        runner.expectEqual(deleteNote.risk, .high)
        runner.expectEqual(deleteNote.requiresApproval, true)

        let submit = MCPToolPolicy.classify(server: "s", tool: tool("submit_order"))
        runner.expectEqual(submit.risk, .high)

        let send = MCPToolPolicy.classify(server: "s", tool: tool("sendEmail"))
        runner.expectEqual(send.risk, .high)

        let readClaimWrite = MCPToolPolicy.classify(server: "s", tool: tool("write_file", readOnly: true))
        runner.expectEqual(readClaimWrite.requiresApproval, true)
        runner.expectEqual(readClaimWrite.readOnly, false)

        // An unannotated read-sounding name still requires approval.
        let maybeRead = MCPToolPolicy.classify(server: "s", tool: tool("get_secret_value"))
        runner.expectEqual(maybeRead.requiresApproval, true)
    }
}

@MainActor
func runMCPClientTests(_ runner: TestRunner) async {
    await runner.run("MCP manager connects over stdio, lists tools with policy and calls them") {
        let root = makeTempDirectory("mcp-stdio")
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fake_mcp_server.py")
        try fakeMCPPythonServer.write(to: script, atomically: true, encoding: .utf8)

        let configs = [
            MCPServerConfiguration(
                name: "fake",
                transport: .stdio(command: "python3", arguments: [script.path], environment: ["MCP_TEST_FLAG": "1"]),
                enabled: true,
                origin: root.path
            ),
            MCPServerConfiguration(
                name: "broken",
                transport: .stdio(command: "definitely-not-a-real-mcp-command-xyz", arguments: [], environment: [:]),
                enabled: true,
                origin: root.path
            ),
            MCPServerConfiguration(
                name: "off",
                transport: .stdio(command: "echo", arguments: ["hi"], environment: [:]),
                enabled: false,
                origin: root.path
            )
        ]
        let manager = MCPManager(configurations: configs, projectRoot: root)
        defer { Task { await manager.shutdown() } }

        let definitions = await manager.toolDefinitions()
        let names = definitions.map(\.name)
        // Pagination: list_labels comes from page 2.
        runner.expect(names.contains("mcp__fake__get_weather"), "names: \(names)")
        runner.expect(names.contains("mcp__fake__create_note"), "names: \(names)")
        runner.expect(names.contains("mcp__fake__delete_note"), "names: \(names)")
        runner.expect(names.contains("mcp__fake__update_issue"), "names: \(names)")
        runner.expect(names.contains("mcp__fake__list_labels"), "names: \(names)")
        runner.expect(!names.contains { $0.contains("broken") }, "failed server must not expose tools")

        func def(_ name: String) -> ToolDefinition? { definitions.first { $0.name == name } }
        let weather = def("mcp__fake__get_weather")
        runner.expectEqual(weather?.requiresApproval, false)
        runner.expectEqual(weather?.risk, .low)
        runner.expectEqual(weather?.source, .mcp(server: "fake"))
        runner.expectEqual(weather?.title, "Weather")
        runner.expectEqual(weather?.parameters["required"]?.arrayValue?.compactMap(\.stringValue), ["city"])
        runner.expect(weather?.description.contains("MCP server: fake") == true)
        runner.expectEqual(def("mcp__fake__create_note")?.requiresApproval, true)
        runner.expectEqual(def("mcp__fake__create_note")?.risk, .medium)
        runner.expectEqual(def("mcp__fake__delete_note")?.risk, .high)
        runner.expectEqual(def("mcp__fake__update_issue")?.requiresApproval, true)
        runner.expectEqual(def("mcp__fake__list_labels")?.requiresApproval, false)

        // Read tool call returns text content.
        let weatherResult = try await manager.callTool(exposedName: "mcp__fake__get_weather", arguments: ["city": "Paris"])
        runner.expectEqual(weatherResult.summary, "MCP fake/get_weather: Sunny in Paris")
        runner.expect(weatherResult.modelContent.contains("Sunny in Paris"), "content: \(weatherResult.modelContent)")

        // JSON-looking text stays structured JSON for the model.
        let labels = try await manager.callTool(exposedName: "mcp__fake__list_labels", arguments: [:])
        let labelsJSON = JSONValue.parsed(labels.modelContent)
        runner.expectEqual(labelsJSON?["labels"]?.arrayValue?.compactMap(\.stringValue), ["bug", "enhancement"])

        // Write tool call works when explicitly invoked (approval happens upstream).
        let note = try await manager.callTool(exposedName: "mcp__fake__create_note", arguments: ["text": "hello"])
        runner.expect(note.modelContent.contains("Note saved: hello"), "content: \(note.modelContent)")

        // isError: true becomes a tool failure.
        do {
            _ = try await manager.callTool(exposedName: "mcp__fake__delete_note", arguments: [:])
            runner.expect(false, "isError result should throw")
        } catch let error as ToolExecutionError {
            guard case .failed(let message) = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
            runner.expect(message.contains("cannot run delete_note"), "message: \(message)")
        }

        // Unknown exposed tool (for example one on the failed server) reports clearly.
        do {
            _ = try await manager.callTool(exposedName: "mcp__broken__anything", arguments: [:])
            runner.expect(false, "unknown tool should throw")
        } catch let error as ToolExecutionError {
            guard case .notConfigured = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
        }

        let statuses = await manager.statuses()
        runner.expectEqual(statuses.map(\.name), ["fake", "broken", "off"])
        func status(_ name: String) -> MCPServerStatus? { statuses.first { $0.name == name } }
        runner.expectEqual(status("fake")?.state, .connected)
        runner.expectEqual(status("fake")?.toolCount, 5)
        runner.expectEqual(status("fake")?.tools.first { $0.exposedName == "mcp__fake__get_weather" }?.readOnly, true)
        runner.expectEqual(status("fake")?.tools.first { $0.exposedName == "mcp__fake__create_note" }?.readOnly, false)
        if case .failed(let message)? = status("broken")?.state {
            runner.expect(!message.isEmpty, "failure message should explain the problem")
        } else {
            runner.expect(false, "broken server should be marked failed")
        }
        runner.expectEqual(status("off")?.state, .disabled)
        runner.expectEqual(status("off")?.toolCount, 0)

        // Refresh reconnects and keeps the tool list.
        await manager.refresh()
        let refreshed = await manager.toolDefinitions()
        runner.expectEqual(refreshed.map(\.name), names)
        await manager.shutdown()
    }

    await runner.run("MCP manager talks Streamable HTTP, echoes session id and parses SSE responses") {
        let root = makeTempDirectory("mcp-http")
        defer { try? FileManager.default.removeItem(at: root) }
        let session = RoutingURLProtocol.makeSession()

        RoutingURLProtocol.install { request, body in
            let text = body.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let payload = JSONValue.parsed(text)
            let method = payload?["method"]?.stringValue ?? ""
            let id = payload?["id"] ?? .null
            switch method {
            case "initialize":
                return .init(
                    statusCode: 200,
                    headers: ["Content-Type": "application/json", "Mcp-Session-Id": "sess-42"],
                    body: Data("{\"jsonrpc\":\"2.0\",\"id\":\(id.jsonString()),\"result\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"remote-test\",\"version\":\"1\"}}}".utf8)
                )
            case "notifications/initialized":
                return .init(statusCode: 202, headers: [:], body: Data())
            case "tools/list":
                let tools = """
                {"tools":[
                  {"name":"search_docs","description":"Search docs","inputSchema":{"type":"object","properties":{"q":{"type":"string"}}},"annotations":{"readOnlyHint":true}},
                  {"name":"send_email","description":"Send an email","inputSchema":{"type":"object","properties":{"to":{"type":"string"}}}}
                ]}
                """
                return .init(
                    statusCode: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data("{\"jsonrpc\":\"2.0\",\"id\":\(id.jsonString()),\"result\":\(tools)}".utf8)
                )
            case "tools/call":
                let name = payload?["params"]?["name"]?.stringValue ?? ""
                let args = payload?["params"]?["arguments"] ?? .object([:])
                let resultValue: JSONValue = [
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "content": [
                            [
                                "type": "text",
                                "text": .string("SSE result for \(name): \(args.jsonString())")
                            ]
                        ]
                    ]
                ]
                let result = resultValue.jsonString()
                return .init(
                    statusCode: 200,
                    headers: ["Content-Type": "text/event-stream; charset=utf-8"],
                    body: Data(": keepalive\n\nevent: message\ndata: \(result)\n\n".utf8)
                )
            default:
                return .init(statusCode: 200, headers: ["Content-Type": "application/json"], body: Data("{\"jsonrpc\":\"2.0\",\"id\":\(id.jsonString()),\"error\":{\"code\":-32601,\"message\":\"nope\"}}".utf8))
            }
        }
        defer { RoutingURLProtocol.reset() }

        let configs = [
            MCPServerConfiguration(
                name: "remote",
                transport: .http(url: URL(string: "https://mcp.example.com/mcp")!, headers: ["Authorization": "Bearer http-token", "X-Custom": "yes"]),
                enabled: true,
                origin: "test"
            )
        ]
        let manager = MCPManager(configurations: configs, projectRoot: root, session: session)
        defer { Task { await manager.shutdown() } }

        let definitions = await manager.toolDefinitions()
        runner.expectEqual(definitions.map(\.name), ["mcp__remote__search_docs", "mcp__remote__send_email"])
        runner.expectEqual(definitions.first?.requiresApproval, false)
        runner.expectEqual(definitions.last?.requiresApproval, true)
        runner.expectEqual(definitions.last?.risk, .high)

        let result = try await manager.callTool(exposedName: "mcp__remote__search_docs", arguments: ["q": "swift"])
        runner.expect(result.modelContent.contains("SSE result for search_docs"), "content: \(result.modelContent)")
        runner.expect(result.modelContent.contains("swift"), "arguments should reach the server")
        runner.expect(result.summary.contains("MCP remote/search_docs"), "summary: \(result.summary)")

        let recorded = RoutingURLProtocol.recordedRequests()
        runner.expectEqual(recorded.count, 4) // initialize, initialized, tools/list, tools/call
        let methodsSeen = recorded.compactMap { item -> String? in
            guard let data = item.body, let text = String(data: data, encoding: .utf8) else { return nil }
            return JSONValue.parsed(text)?["method"]?.stringValue
        }
        let toolsCall = recorded.last
        runner.expectEqual(toolsCall?.request.value(forHTTPHeaderField: "Mcp-Session-Id"), "sess-42")
        runner.expectEqual(toolsCall?.request.value(forHTTPHeaderField: "Authorization"), "Bearer http-token")
        runner.expectEqual(toolsCall?.request.value(forHTTPHeaderField: "X-Custom"), "yes")
        runner.expectEqual(toolsCall?.request.value(forHTTPHeaderField: "Accept"), "application/json, text/event-stream")
        runner.expectEqual(toolsCall?.request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        // The first initialize request must not carry a session header.
        runner.expectNil(recorded.first?.request.value(forHTTPHeaderField: "Mcp-Session-Id"))
        runner.expectEqual(methodsSeen, ["initialize", "notifications/initialized", "tools/list", "tools/call"])
        await manager.shutdown()
    }

    await runner.run("MCP HTTP errors and JSON-RPC errors surface cleanly") {
        let session = RoutingURLProtocol.makeSession()
        RoutingURLProtocol.install { _, body in
            let payload = body.flatMap { String(data: $0, encoding: .utf8) }.flatMap(JSONValue.parsed)
            let method = payload?["method"]?.stringValue ?? ""
            let id = payload?["id"] ?? .null
            if method == "initialize" {
                return .init(statusCode: 200, headers: ["Content-Type": "application/json"], body: Data("{\"jsonrpc\":\"2.0\",\"id\":\(id.jsonString()),\"result\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{}}}".utf8))
            }
            if method == "notifications/initialized" {
                return .init(statusCode: 202, headers: [:], body: Data())
            }
            if method == "tools/list" {
                return .init(statusCode: 200, headers: ["Content-Type": "application/json"], body: Data("{\"jsonrpc\":\"2.0\",\"id\":\(id.jsonString()),\"result\":{\"tools\":[{\"name\":\"ping\",\"description\":\"ping\",\"inputSchema\":{\"type\":\"object\"},\"annotations\":{\"readOnlyHint\":true}}]}}".utf8))
            }
            return .init(statusCode: 200, headers: ["Content-Type": "application/json"], body: Data("{\"jsonrpc\":\"2.0\",\"id\":\(id.jsonString()),\"error\":{\"code\":-32000,\"message\":\"server exploded\"}}".utf8))
        }
        defer { RoutingURLProtocol.reset() }
        let configs = [
            MCPServerConfiguration(
                name: "flaky",
                transport: .http(url: URL(string: "https://flaky.example/mcp")!, headers: [:]),
                enabled: true,
                origin: "test"
            )
        ]
        let manager = MCPManager(configurations: configs, projectRoot: nil, session: session)
        defer { Task { await manager.shutdown() } }
        let definitions = await manager.toolDefinitions()
        runner.expectEqual(definitions.map(\.name), ["mcp__flaky__ping"])
        do {
            _ = try await manager.callTool(exposedName: "mcp__flaky__ping", arguments: [:])
            runner.expect(false, "RPC error should throw")
        } catch let error as ToolExecutionError {
            guard case .failed(let message) = error else {
                runner.expect(false, "unexpected error: \(error)")
                return
            }
            runner.expect(message.contains("server exploded"), "message: \(message)")
        }
        await manager.shutdown()
    }

    await runner.run("tool runtime exposes MCP tools alongside built-ins and routes execution") {
        let root = makeTempDirectory("mcp-runtime")
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fake_mcp_server.py")
        try fakeMCPPythonServer.write(to: script, atomically: true, encoding: .utf8)
        let configs = [
            MCPServerConfiguration(
                name: "fake",
                transport: .stdio(command: "python3", arguments: [script.path], environment: [:]),
                enabled: true,
                origin: root.path
            )
        ]
        let load = MCPConfigurationLoadResult(servers: configs, sourcePath: root.appendingPathComponent("mcp.json").path, error: nil)
        let runtime = ToolRuntime(
            jobBoard: JobBoardClient(session: RoutingURLProtocol.makeSession()),
            applicationStore: ApplicationStore(root: root.appendingPathComponent("applications")),
            configuration: JobToolConfiguration(dataDirectory: root),
            skillLibrary: .empty,
            toolsEnabledBox: ToolsEnabledBox(enabled: true),
            mcpConfiguration: load,
            projectRoot: root
        )
        defer { Task { await runtime.mcpManager.shutdown() } }

        let definitions = await runtime.definitions()
        runner.expect(definitions.contains { $0.name == "mcp__fake__get_weather" && $0.source == .mcp(server: "fake") }, "MCP tool should be listed")
        runner.expect(definitions.contains { $0.name == "search_jobs" && $0.source == .builtIn }, "built-ins stay available")
        runner.expect(!definitions.contains { $0.name == "load_skill" }, "no load_skill when no skills exist")

        let result = try await runtime.execute(name: "mcp__fake__get_weather", argumentsJSON: "{\"city\":\"Berlin\"}")
        runner.expectEqual(result.summary, "MCP fake/get_weather: Sunny in Berlin")
        runner.expect(result.modelContent.contains("Sunny in Berlin"))

        let snapshot = await runtime.snapshot()
        runner.expectEqual(snapshot.mcpServers.count, 1)
        runner.expectEqual(snapshot.mcpServers.first?.state, .connected)
        runner.expectEqual(snapshot.mcpSourcePath, load.sourcePath)

        // Toggling tools off hides MCP tools too.
        runtime.toolsEnabledBox.update(false)
        let offDefs = await runtime.definitions()
        runner.expect(offDefs.isEmpty, "disabled runtime must not expose MCP tools")
        await runtime.mcpManager.shutdown()
    }
}
