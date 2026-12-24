import Foundation

/// Where a tool came from. Built-in tools ship with JobPilot; skill and MCP
/// tools are loaded from the project's `skills/` folder or configured servers.
enum ToolSource: Equatable, Sendable {
    case builtIn
    case skill
    case mcp(server: String)

    var label: String {
        switch self {
        case .builtIn: return "Built-in"
        case .skill: return "Skill"
        case .mcp(let server): return "MCP · \(server)"
        }
    }
}

/// The contract for one tool exposed to a live model, and the metadata used to
/// decide whether it can run automatically or needs an Approve once card.
struct ToolDefinition: Equatable, Sendable {
    let name: String
    let title: String
    let description: String
    /// JSON schema object (type: "object" with properties/required).
    let parameters: JSONValue
    let risk: ToolRisk
    let requiresApproval: Bool
    let source: ToolSource
    /// Short sentence shown on the approval card and waiting hint.
    let approvalSummary: String?

    init(
        name: String,
        title: String,
        description: String,
        parameters: JSONValue,
        risk: ToolRisk,
        requiresApproval: Bool,
        source: ToolSource = .builtIn,
        approvalSummary: String? = nil
    ) {
        self.name = name
        self.title = title
        self.description = description
        self.parameters = parameters
        self.risk = risk
        self.requiresApproval = requiresApproval
        self.source = source
        self.approvalSummary = approvalSummary
    }
}

/// Result of executing a tool: a short human summary for the card and the
/// content fed back to the model as a `role: "tool"` message.
struct ToolExecutionResult: Equatable, Sendable {
    let summary: String
    let modelContent: String

    init(summary: String, modelContent: String) {
        self.summary = summary
        self.modelContent = modelContent
    }
}

enum ToolExecutionError: LocalizedError, Equatable {
    case invalidArguments(String)
    case missingArgument(String)
    case unknownTool(String)
    case notConfigured(String)
    case notFound(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments(let detail):
            return "Invalid tool arguments: \(detail)"
        case .missingArgument(let name):
            return "Missing required argument: \(name)."
        case .unknownTool(let name):
            return "Unknown tool: \(name)."
        case .notConfigured(let detail):
            return detail
        case .notFound(let detail):
            return detail
        case .failed(let detail):
            return detail
        }
    }
}

/// One executable tool owned by the built-in toolkit, a skill or an MCP server.
protocol AgentTool: Sendable {
    var definition: ToolDefinition { get }
    func execute(arguments: [String: JSONValue]) async throws -> ToolExecutionResult
}

/// The runtime surface `LiveChatService` uses when talking to a model with
/// tool calling enabled. `ToolRuntime` is the production implementation;
/// tests can substitute a small deterministic double.
protocol AgentToolRuntime: Sendable {
    /// Read dynamically so the Settings toggle takes effect on the next run.
    func toolsEnabled() -> Bool
    func definitions() async -> [ToolDefinition]
    func execute(name: String, argumentsJSON: String) async throws -> ToolExecutionResult
    /// Skill names understood by `systemPromptContext`, for `/skill <name>`.
    func skillNames() -> [String]
    /// Extra system-prompt text for this request (skills index + active skill
    /// instructions, or empty when skills are unavailable/disabled).
    func systemPromptContext(for request: ChatRequest, forcedSkillName: String?) -> String
}

enum ToolArgumentParsing {
    /// Parses the JSON object a model supplied as function arguments.
    ///
    /// Models are inconsistent: arguments may arrive as a JSON string, a
    /// markdown-fenced block, an object nested under `arguments`/`input`, or
    /// JSON with literal newlines inside cover-letter strings and trailing
    /// commas. All of those are repaired here. Keys are normalized to
    /// snake_case so `jobId`, `resumePath`, `coverLetter` and `applicationId`
    /// match the tool schemas.
    static func parse(_ raw: String) throws -> [String: JSONValue] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }
        guard let object = decodeObject(trimmed) else {
            throw ToolExecutionError.invalidArguments("arguments are not valid JSON")
        }
        return object
    }

    private static func decodeObject(_ raw: String) -> [String: JSONValue]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Parse as-is. This also handles a JSON-encoded string containing
        //    the arguments object (double-encoded tool arguments).
        if let direct = objectOrNestedString(from: trimmed) { return direct }

        // 2. Strip markdown fences / surrounding prose and repair common
        //    model mistakes (literal newlines in strings, trailing commas).
        let stripped = stripCodeFencesAndProse(trimmed)
        guard !stripped.isEmpty else { return nil }
        var candidates: [String] = []
        if stripped != trimmed { candidates.append(stripped) }
        let repaired = repairJSON(stripped)
        if repaired != stripped { candidates.append(repaired) }
        if candidates.isEmpty { candidates.append(repaired) }
        for candidate in candidates {
            if let decoded = objectOrNestedString(from: candidate) { return decoded }
        }
        return nil
    }

    private static func objectOrNestedString(from candidate: String) -> [String: JSONValue]? {
        guard let value = JSONValue.parsed(candidate) else { return nil }
        switch value {
        case .object(let object):
            if let unwrapped = unwrapSingleWrapper(object) { return unwrapped }
            return normalizeKeys(object)
        case .string(let inner):
            let nested = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            guard nested != candidate, !nested.isEmpty else { return nil }
            return decodeObject(nested)
        default:
            return nil
        }
    }

    // MARK: Repair

    /// Removes markdown code fences and prose around an embedded JSON object.
    static func stripCodeFencesAndProse(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let newline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: newline)...])
            } else {
                text = ""
            }
            if let closing = text.range(of: "```", options: .backwards) {
                text = String(text[..<closing.lowerBound])
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !text.hasPrefix("{"), let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") {
            text = String(text[start...end]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    /// Escapes raw control characters inside JSON string literals (the usual
    /// culprit is a literal newline in a cover letter) and drops trailing
    /// commas before `}` or `]`. Quote-aware, so string content is untouched.
    static func repairJSON(_ raw: String) -> String {
        var escapedText = ""
        escapedText.reserveCapacity(raw.count + 16)
        var inString = false
        var escaped = false
        for character in raw {
            if inString {
                if escaped {
                    escapedText.append(character)
                    escaped = false
                    continue
                }
                if character == "\\" {
                    escapedText.append(character)
                    escaped = true
                    continue
                }
                if character == "\"" {
                    inString = false
                    escapedText.append(character)
                    continue
                }
                switch character {
                case "\n":
                    escapedText += "\\n"
                case "\r":
                    escapedText += "\\r"
                case "\t":
                    escapedText += "\\t"
                default:
                    if let scalar = character.unicodeScalars.first, scalar.value < 0x20 {
                        escapedText += String(format: "\\u%04x", scalar.value)
                    } else {
                        escapedText.append(character)
                    }
                }
            } else {
                if character == "\"" { inString = true }
                escapedText.append(character)
            }
        }
        return stripTrailingCommas(escapedText)
    }

    private static func stripTrailingCommas(_ text: String) -> String {
        let characters = Array(text)
        var result = ""
        result.reserveCapacity(characters.count)
        var inString = false
        var escaped = false
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if inString {
                result.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                index += 1
                continue
            }
            if character == "\"" {
                inString = true
                result.append(character)
                index += 1
                continue
            }
            if character == "," {
                var next = index + 1
                while next < characters.count, characters[next].isWhitespace { next += 1 }
                if next < characters.count, characters[next] == "}" || characters[next] == "]" {
                    index += 1
                    continue
                }
            }
            result.append(character)
            index += 1
        }
        return result
    }

    // MARK: Normalization

    /// Some models wrap the real arguments one level deep, for example
    /// `{"arguments": {"job_id": "..."}}` or `{"name": ..., "arguments": ...}`.
    private static func unwrapSingleWrapper(_ object: [String: JSONValue]) -> [String: JSONValue]? {
        let wrapperKeys: Set<String> = ["arguments", "parameters", "params"]
        let metadataKeys: Set<String> = wrapperKeys.union(["name", "id", "type", "tool", "tool_name", "function"])
        let lowercasedKeys = Set(object.keys.map { $0.lowercased() })
        guard lowercasedKeys.isSubset(of: metadataKeys) else { return nil }
        for (key, value) in object where wrapperKeys.contains(key.lowercased()) {
            switch value {
            case .object(let inner):
                return normalizeKeys(inner)
            case .string(let raw):
                if let nested = decodeObject(raw) { return nested }
            default:
                break
            }
        }
        return nil
    }

    static func normalizeKeys(_ object: [String: JSONValue]) -> [String: JSONValue] {
        var normalized: [String: JSONValue] = [:]
        for (key, value) in object {
            normalized[snakeCaseKey(key)] = value
        }
        return normalized
    }

    /// `jobId` → `job_id`, `applicationID` → `application_id`,
    /// `ResumePath` → `resume_path`, `remote-only` → `remote_only`.
    static func snakeCaseKey(_ raw: String) -> String {
        let characters = Array(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        var result = ""
        for (index, character) in characters.enumerated() {
            if character == "-" || character == " " || character == "." {
                if result.last != "_" { result.append("_") }
                continue
            }
            if character.isUppercase {
                if index > 0 {
                    let previous = characters[index - 1]
                    let nextIsLower = index + 1 < characters.count && characters[index + 1].isLowercase
                    if previous.isLowercase || previous.isNumber || (previous.isUppercase && nextIsLower) {
                        if result.last != "_" { result.append("_") }
                    }
                }
                result.append(contentsOf: character.lowercased())
            } else {
                result.append(character)
            }
        }
        while result.contains("__") {
            result = result.replacingOccurrences(of: "__", with: "_")
        }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    }

    /// Normalises arguments for display on the approval card.
    static func prettyArguments(_ raw: String) -> String {
        guard let object = try? parse(raw) else { return raw }
        return JSONValue.object(object).jsonString()
    }

    /// Trims oversized tool results before sending them back to a provider.
    static func capped(_ content: String, limit: Int) -> String {
        guard content.count > limit else { return content }
        let prefix = String(content.prefix(limit))
        return prefix + "\n…[truncated \(content.count - limit) characters]"
    }
}
