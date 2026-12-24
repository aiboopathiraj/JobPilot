import Foundation

/// Extracts a human-readable message from the error shapes used by
/// OpenAI-compatible providers and their proxies.
enum APIErrorParser {
    static func message(from data: Data) -> String? {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            return nil
        }
        return message(fromJSONObject: dictionary)
    }

    static func message(fromJSONObject dictionary: [String: Any]) -> String? {
        if let error = dictionary["error"] as? [String: Any] {
            if let text = nonEmptyString(error["message"]) {
                return sanitize(text)
            }
            if let type = nonEmptyString(error["type"]) {
                return sanitize(type)
            }
            if let code = error["code"], !(code is NSNull) {
                return sanitize(String(describing: code))
            }
        }
        if let error = nonEmptyString(dictionary["error"]) {
            return sanitize(error)
        }
        for key in ["message", "detail", "error_description"] {
            if let text = nonEmptyString(dictionary[key]) {
                return sanitize(text)
            }
        }
        return nil
    }

    /// Plain-text or HTML error bodies (for example Cloudflare pages) become a
    /// short single-line summary instead of raw markup.
    static func plainText(from data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        let raw = String(decoding: data, as: UTF8.self)
        let withoutTags = raw.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let cleaned = sanitize(withoutTags)
        return cleaned.isEmpty ? nil : cleaned
    }

    static func sanitize(_ text: String, limit: Int = 280) -> String {
        let parts = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let collapsed = parts.joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Flexible `content` value: OpenAI-style string content, or an array of text
/// parts returned by some compatible gateways.
enum ResponseTextContent: Decodable, Equatable {
    case text(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            self = .text(string)
            return
        }
        if let parts = try? container.decode([Part].self) {
            self = .text(parts.compactMap { $0.text }.joined())
            return
        }
        self = .text("")
    }

    var text: String {
        switch self {
        case .text(let value): return value
        }
    }

    private struct Part: Decodable {
        let text: String?
    }
}

/// One incremental (or complete, for non-stream responses) tool-call fragment.
struct ToolCallDelta: Equatable, Sendable {
    let index: Int
    let id: String?
    let name: String?
    let argumentsDelta: String?
}

/// Incremental parser for OpenAI-compatible chat completion streams.
///
/// It surfaces `choices[].delta.content` as `.text` and
/// `choices[].delta.tool_calls[]` as `.toolCall` fragments. Reasoning fields
/// (`reasoning`, `reasoning_content`, `reasoning_details`) and usage chunks are
/// deliberately ignored.
struct ChatStreamParser {
    enum Event: Equatable {
        case text(String)
        case toolCall(ToolCallDelta)
        case done
        case failure(String)
    }

    private var dataLines: [String] = []
    private var finished = false

    mutating func consume(line: String) -> [Event] {
        guard !finished else { return [] }
        if line.isEmpty {
            return flushPendingData()
        }
        if line.hasPrefix(":") {
            return []
        }
        guard let colon = line.firstIndex(of: ":") else {
            return []
        }
        let field = String(line[..<colon])
        var value = String(line[line.index(after: colon)...])
        if value.hasPrefix(" ") {
            value.removeFirst()
        }
        if field == "data" {
            dataLines.append(value)
        }
        // `event:`, `id:` and `retry:` carry no content for chat completions.
        return []
    }

    mutating func finish() -> [Event] {
        guard !finished else { return [] }
        return flushPendingData()
    }

    private mutating func flushPendingData() -> [Event] {
        guard !dataLines.isEmpty else { return [] }
        let payload = dataLines.joined(separator: "\n")
        dataLines.removeAll(keepingCapacity: true)
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed == "[DONE]" {
            finished = true
            return [.done]
        }
        return Self.parse(payload: trimmed)
    }

    static func parse(payload: String) -> [Event] {
        let data = Data(payload.utf8)
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            // Ignore malformed keepalive events; providers occasionally send
            // incomplete JSON comments that are not actual content.
            return []
        }
        if let message = APIErrorParser.message(fromJSONObject: dictionary) {
            return [.failure(message)]
        }
        guard let chunk = try? JSONDecoder().decode(StreamChunk.self, from: data) else {
            return []
        }
        guard let delta = chunk.choices?.first?.delta else {
            return []
        }
        var events: [Event] = []
        if let text = delta.content?.text, !text.isEmpty {
            events.append(.text(text))
        }
        if let calls = delta.toolCalls, !calls.isEmpty {
            for (offset, call) in calls.enumerated() {
                guard let fragment = call.delta(index: call.index ?? offset) else { continue }
                events.append(.toolCall(fragment))
            }
        }
        return events
    }

    static func events(fromCompletionData data: Data) -> [Event] {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            return []
        }
        if let message = APIErrorParser.message(fromJSONObject: dictionary) {
            return [.failure(message)]
        }
        guard let response = try? JSONDecoder().decode(CompletionResponse.self, from: data),
              let message = response.choices?.first?.message else {
            return []
        }
        var events: [Event] = []
        if let text = message.content?.text, !text.isEmpty {
            events.append(.text(text))
        }
        if let calls = message.toolCalls, !calls.isEmpty {
            for (offset, call) in calls.enumerated() {
                guard let fragment = call.delta(index: call.index ?? offset) else { continue }
                events.append(.toolCall(fragment))
            }
        }
        return events
    }

    private struct ToolCallChunk: Decodable {
        struct Function: Decodable {
            let name: String?
            let arguments: JSONValue?
        }
        let index: Int?
        let id: String?
        let type: String?
        let function: Function?

        func delta(index: Int) -> ToolCallDelta? {
            let cleanID = id?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanName = function?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let argumentsText: String?
            switch function?.arguments {
            case .string(let raw)?:
                argumentsText = raw
            case .some(let other) where !other.isNull:
                argumentsText = other.jsonString()
            default:
                argumentsText = nil
            }
            let hasID = !(cleanID ?? "").isEmpty
            let hasName = !(cleanName ?? "").isEmpty
            let hasArguments = !(argumentsText ?? "").isEmpty
            guard hasID || hasName || hasArguments else { return nil }
            return ToolCallDelta(
                index: index,
                id: hasID ? cleanID : nil,
                name: hasName ? cleanName : nil,
                argumentsDelta: hasArguments ? argumentsText : nil
            )
        }
    }

    private struct StreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: ResponseTextContent?
                let toolCalls: [ToolCallChunk]?

                enum CodingKeys: String, CodingKey {
                    case content
                    case toolCalls = "tool_calls"
                }
            }
            let delta: Delta?
        }
        let choices: [Choice]?
    }

    private struct CompletionResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: ResponseTextContent?
                let toolCalls: [ToolCallChunk]?

                enum CodingKeys: String, CodingKey {
                    case content
                    case toolCalls = "tool_calls"
                }
            }
            let message: Message?
        }
        let choices: [Choice]?
    }
}
