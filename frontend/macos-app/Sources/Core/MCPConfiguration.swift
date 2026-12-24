import Foundation

/// One MCP server entry from `mcp.json`. stdio servers launch a local command;
/// HTTP servers POST JSON-RPC to a Streamable HTTP endpoint.
struct MCPServerConfiguration: Equatable, Sendable {
    enum Transport: Equatable, Sendable {
        case stdio(command: String, arguments: [String], environment: [String: String])
        case http(url: URL, headers: [String: String])
    }

    let name: String
    let transport: Transport
    let enabled: Bool
    let origin: String

    var transportLabel: String {
        switch transport {
        case .stdio(let command, let arguments, _):
            let suffix = arguments.isEmpty ? "" : " " + arguments.joined(separator: " ")
            let line = (command + suffix).trimmingCharacters(in: .whitespacesAndNewlines)
            return line.count > 64 ? String(line.prefix(61)) + "…" : line
        case .http(let url, _):
            return url.host.map { "HTTP · \($0)" } ?? url.absoluteString
        }
    }
}

struct MCPConfigurationLoadResult: Equatable, Sendable {
    let servers: [MCPServerConfiguration]
    let sourcePath: String?
    let error: String?

    static let empty = MCPConfigurationLoadResult(servers: [], sourcePath: nil, error: nil)

    var enabledServers: [MCPServerConfiguration] {
        servers.filter(\.enabled)
    }
}

enum MCPConfigurationError: LocalizedError, Equatable {
    case unreadable(String)
    case invalidJSON(String)
    case noServers
    case invalidServer(name: String, reason: String)
    case missingEnvironmentVariable(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let path):
            return "Couldn't read MCP config at \(path)."
        case .invalidJSON(let detail):
            return "MCP config isn't valid JSON: \(detail)"
        case .noServers:
            return "MCP config has no servers under “mcpServers”."
        case .invalidServer(let name, let reason):
            return "MCP server “\(name)” is invalid: \(reason)"
        case .missingEnvironmentVariable(let name):
            return "MCP config references ${\(name)}, but that environment variable isn't set. Export it before launching ./scripts/run.sh."
        }
    }
}

/// Parses the familiar `mcpServers` JSON shape:
///
/// ```json
/// {
///   "mcpServers": {
///     "filesystem": { "command": "npx", "args": ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"] },
///     "remote": { "url": "https://example.com/mcp", "headers": { "Authorization": "Bearer ${TOKEN}" } },
///     "off": { "command": "...", "disabled": true }
///   }
/// }
/// ```
///
/// `${VAR}` references in any string are expanded from the process
/// environment so tokens can stay out of `mcp.json`.
enum MCPConfigurationLoader {
    static func parse(
        data: Data,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        origin: String = "inline",
        baseDirectory: URL? = nil
    ) throws -> [MCPServerConfiguration] {
        guard let root = JSONValue.parsed(String(data: data, encoding: .utf8) ?? "") else {
            throw MCPConfigurationError.invalidJSON("the file must contain a JSON object")
        }
        guard case .object(let object) = root else {
            throw MCPConfigurationError.invalidJSON("the top level must be a JSON object")
        }
        let serversObject: [String: JSONValue]
        if case .object(let map)? = object["mcpServers"] {
            serversObject = map
        } else if object["mcpServers"] != nil {
            throw MCPConfigurationError.invalidJSON("“mcpServers” must be an object")
        } else {
            // Tolerate a flat map of server names at the top level.
            serversObject = object
        }
        guard !serversObject.isEmpty else { throw MCPConfigurationError.noServers }

        var servers: [MCPServerConfiguration] = []
        for name in serversObject.keys.sorted() {
            guard case .object(let entry)? = serversObject[name] else {
                throw MCPConfigurationError.invalidServer(name: name, reason: "expected an object")
            }
            let enabled = !(entry["disabled"]?.boolValue ?? false)
                && (entry["enabled"]?.boolValue ?? true)

            let explicitHTTP = ["transport", "type"].compactMap { entry[$0]?.stringValue?.lowercased() }
                .contains { $0.contains("http") || $0 == "sse" }
            if let urlRaw = entry["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !urlRaw.isEmpty {
                let expandedURL = try expand(urlRaw, environment: environment)
                guard let url = URL(string: expandedURL),
                      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                      let host = url.host, !host.isEmpty else {
                    throw MCPConfigurationError.invalidServer(name: name, reason: "“url” must be an http(s) URL")
                }
                var headers: [String: String] = [:]
                if case .object(let rawHeaders)? = entry["headers"] {
                    for (key, value) in rawHeaders {
                        guard let text = value.stringValue else { continue }
                        headers[try expand(key, environment: environment)] = try expand(text, environment: environment)
                    }
                }
                servers.append(MCPServerConfiguration(
                    name: name,
                    transport: .http(url: url, headers: headers),
                    enabled: enabled,
                    origin: origin
                ))
                continue
            }

            if let commandRaw = entry["command"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !commandRaw.isEmpty {
                let expandedCommand = try expand(commandRaw, environment: environment)
                let command = resolveCommand(expandedCommand, baseDirectory: baseDirectory)
                var arguments: [String] = []
                if case .array(let rawArguments)? = entry["args"] {
                    for value in rawArguments {
                        guard let text = value.stringValue else { continue }
                        arguments.append(try expand(text, environment: environment))
                    }
                }
                var serverEnvironment: [String: String] = [:]
                if case .object(let rawEnv)? = entry["env"] {
                    for (key, value) in rawEnv {
                        guard let text = value.stringValue else { continue }
                        serverEnvironment[try expand(key, environment: environment)] = try expand(text, environment: environment)
                    }
                }
                servers.append(MCPServerConfiguration(
                    name: name,
                    transport: .stdio(command: command, arguments: arguments, environment: serverEnvironment),
                    enabled: enabled,
                    origin: origin
                ))
                continue
            }

            if explicitHTTP {
                throw MCPConfigurationError.invalidServer(name: name, reason: "HTTP transport needs a “url”")
            }
            throw MCPConfigurationError.invalidServer(name: name, reason: "needs either “command” (stdio) or “url” (HTTP)")
        }
        return servers
    }

    static func load(
        from url: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> [MCPServerConfiguration] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw MCPConfigurationError.unreadable(url.path)
        }
        return try parse(
            data: data,
            environment: environment,
            origin: url.path,
            baseDirectory: url.deletingLastPathComponent()
        )
    }

    /// Locates `mcp.json` without ever requiring it. Explicit env paths win;
    /// otherwise the project root, then the current directory.
    static func locate(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        projectRoot: URL?,
        currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    ) -> URL? {
        let fileManager = FileManager.default
        if let explicit = environment["JOBPILOT_MCP_CONFIG"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            return resolvePath(explicit, relativeTo: projectRoot ?? currentDirectory)
        }
        var candidates: [URL] = []
        if let projectRoot = projectRoot {
            candidates.append(projectRoot.appendingPathComponent("mcp.json"))
        }
        candidates.append(currentDirectory.appendingPathComponent("mcp.json"))
        return candidates.first { fileManager.fileExists(atPath: $0.path) }
    }

    /// Loads the located config, turning parse failures into a displayable
    /// error instead of throwing, so a broken `mcp.json` never blocks chat.
    static func discover(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        projectRoot: URL?,
        currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    ) -> MCPConfigurationLoadResult {
        guard let url = locate(
            environment: environment,
            projectRoot: projectRoot,
            currentDirectory: currentDirectory
        ) else {
            return .empty
        }
        do {
            let servers = try load(from: url, environment: environment)
            return MCPConfigurationLoadResult(servers: servers, sourcePath: url.path, error: nil)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return MCPConfigurationLoadResult(servers: [], sourcePath: url.path, error: message)
        }
    }

    static func resolvePath(_ raw: String, relativeTo base: URL) -> URL {
        let expanded = (raw as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded)
        }
        return base.appendingPathComponent(expanded)
    }

    private static func resolveCommand(_ command: String, baseDirectory: URL?) -> String {
        let expanded = (command as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return expanded
        }
        if expanded.contains("/"), let baseDirectory = baseDirectory {
            return baseDirectory.appendingPathComponent(expanded).standardizedFileURL.path
        }
        return expanded
    }

    /// Replaces `${NAME}` with environment values. Missing variables fail with
    /// the variable name only, never with any partial secret value.
    static func expand(_ text: String, environment: [String: String]) throws -> String {
        guard text.contains("${") else { return text }
        var result = ""
        var remainder = text[...]
        while let start = remainder.range(of: "${") {
            result += remainder[..<start.lowerBound]
            let afterStart = remainder[start.upperBound...]
            guard let end = afterStart.firstIndex(of: "}") else {
                throw MCPConfigurationError.missingEnvironmentVariable(String(afterStart))
            }
            let name = String(afterStart[..<end])
            guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else {
                throw MCPConfigurationError.missingEnvironmentVariable(name)
            }
            guard let value = environment[name], !value.isEmpty else {
                throw MCPConfigurationError.missingEnvironmentVariable(name)
            }
            result += value
            remainder = afterStart[afterStart.index(after: end)...]
        }
        result += remainder
        return result
    }
}
