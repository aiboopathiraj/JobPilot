import Foundation
import CoreFoundation

/// A small, Codable JSON value used for tool schemas, structured arguments and
/// MCP payloads. Literal conformances keep schema definitions readable.
enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    // MARK: - Accessors

    subscript(key: String) -> JSONValue? {
        guard case .object(let dictionary) = self else { return nil }
        return dictionary[key]
    }

    var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    var boolValue: Bool? {
        guard case .bool(let value) = self else { return nil }
        return value
    }

    var intValue: Int? {
        guard case .number(let value) = self else { return nil }
        return Int(value)
    }

    var doubleValue: Double? {
        guard case .number(let value) = self else { return nil }
        return value
    }

    var arrayValue: [JSONValue]? {
        guard case .array(let value) = self else { return nil }
        return value
    }

    var objectValue: [String: JSONValue]? {
        guard case .object(let value) = self else { return nil }
        return value
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    // MARK: - Conversion

    static func int(_ value: Int) -> JSONValue { .number(Double(value)) }

    static func from(any value: Any) -> JSONValue {
        switch value {
        case is NSNull:
            return .null
        case let number as NSNumber:
            // NSNumber bridges booleans (and Swift's `as? Bool` even accepts
            // NSNumber 0/1), so check the CoreFoundation type first.
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            return .number(number.doubleValue)
        case let bool as Bool:
            return .bool(bool)
        case let string as String:
            return .string(string)
        case let array as [Any]:
            return .array(array.map(JSONValue.from(any:)))
        case let dictionary as [String: Any]:
            return .object(dictionary.mapValues(JSONValue.from(any:)))
        default:
            return .null
        }
    }

    /// Parses UTF-8 JSON text into a value. Fragments (strings, numbers) are
    /// accepted as well as objects and arrays.
    static func parsed(_ text: String) -> JSONValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        return JSONValue.from(any: object)
    }

    func jsonString(pretty: Bool = false) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return text
    }
}

// MARK: - Codable

extension JSONValue: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: JSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }
}

// MARK: - Literals

extension JSONValue: ExpressibleByStringLiteral {
    init(stringLiteral value: String) { self = .string(value) }
}

extension JSONValue: ExpressibleByIntegerLiteral {
    init(integerLiteral value: Int) { self = .number(Double(value)) }
}

extension JSONValue: ExpressibleByFloatLiteral {
    init(floatLiteral value: Double) { self = .number(value) }
}

extension JSONValue: ExpressibleByBooleanLiteral {
    init(booleanLiteral value: Bool) { self = .bool(value) }
}

extension JSONValue: ExpressibleByArrayLiteral {
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}

extension JSONValue: ExpressibleByDictionaryLiteral {
    init(dictionaryLiteral elements: (String, JSONValue)...) {
        var dictionary: [String: JSONValue] = [:]
        for (key, value) in elements {
            dictionary[key] = value
        }
        self = .object(dictionary)
    }
}

// MARK: - Argument helpers

/// Typed accessors for model-supplied tool arguments. Models occasionally send
/// numbers as strings, so integer parsing is tolerant.
extension Dictionary where Key == String, Value == JSONValue {
    /// Returns a trimmed non-empty string for the first matching key/alias.
    /// Keys are normalized to snake_case by `ToolArgumentParsing`, and aliases
    /// cover common model spellings (`id`, `path`, `letter`, …).
    func requiredString(_ key: String, aliases: [String] = []) throws -> String {
        if let value = optionalString(key, aliases: aliases) { return value }
        throw ToolExecutionError.missingArgument(key)
    }

    func optionalString(_ key: String, aliases: [String] = []) -> String? {
        for candidate in [key] + aliases {
            if let raw = self[candidate]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                return raw
            }
            // Tolerate numbers supplied where a string is expected (for example
            // a bare Remotive id).
            if let number = self[candidate]?.intValue {
                return String(number)
            }
        }
        return nil
    }

    func optionalInt(_ key: String) -> Int? {
        switch self[key] {
        case .number(let value)?:
            return Int(value)
        case .string(let raw)?:
            return Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    func optionalBool(_ key: String) -> Bool? {
        switch self[key] {
        case .bool(let value)?:
            return value
        case .string(let raw)?:
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        default:
            return nil
        }
    }

    func optionalStringArray(_ key: String) -> [String] {
        guard case .array(let items)? = self[key] else { return [] }
        return items.compactMap { $0.stringValue }
    }
}
