import AppCore
import Foundation

/// What an MCP server asks the user for (MCP's `elicitation/create`): a form, or a page to open (ADR 0224).
public struct MCPForm: Sendable, Equatable {
    public struct Choice: Sendable, Equatable {
        public var value: String
        public var title: String
    }

    public enum Kind: Sendable, Equatable {
        case text(minLength: Int?, maxLength: Int?)
        case number(integer: Bool, minimum: Double?, maximum: Double?)
        case toggle
        case choice([Choice])
        case choices([Choice], minimum: Int?, maximum: Int?)
    }

    public struct Field: Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String
        public var detail: String?
        public var isRequired: Bool
        public var kind: Kind
        public var initial: JSONValue?

        /// Whether the server's limits allow this value. A field left empty is fine unless it's required.
        public func accepts(_ value: JSONValue?) -> Bool {
            guard let value else { return !isRequired }
            switch kind {
            case .text(let low, let high):
                guard let count = value.stringValue?.count else { return false }
                return count >= (low ?? 0) && count <= (high ?? .max)
            case .number(let integer, let low, let high):
                guard let n = value.doubleValue, n.isFinite else { return false }
                return (!integer || n == n.rounded()) && n >= (low ?? -.infinity) && n <= (high ?? .infinity)
            case .toggle:
                return value.boolValue != nil
            case .choice(let choices):
                return choices.contains { $0.value == value.stringValue }
            case .choices(_, let low, let high):
                guard let count = value.arrayValue?.count else { return false }
                return count >= (low ?? 0) && count <= (high ?? .max)
            }
        }
    }

    public var server: String
    public var message: String
    public var fields: [Field] = []
    /// The page to open, when that is what's asked for.
    public var url: URL?

    /// Nil when it asks for something the card can't show: then it can't be answered here.
    init?(server: String, _ params: JSONValue) {
        self.server = server
        message = params["message"]?.stringValue ?? ""
        switch params["mode"]?.stringValue {
        case "url":
            guard let url = params["url"]?.stringValue.flatMap({ URL(string: $0) }), url.host() != nil,
                  ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
            self.url = url
        case "form", nil:
            let schema = params["requestedSchema"], properties = schema?["properties"]?.objectValue ?? [:]
            // The properties come as an object, without an order: the required ones first, in theirs.
            let required = (schema?["required"]?.arrayValue ?? []).compactMap(\.stringValue)
            guard required.allSatisfy({ properties[$0] != nil }) else { return nil }
            for name in required + properties.keys.filter({ !required.contains($0) }).sorted() {
                guard let property = properties[name], let kind = Self.kind(property) else { return nil }
                fields.append(Field(id: name, title: property["title"]?.stringValue ?? name, detail: property["description"]?.stringValue,
                                    isRequired: required.contains(name), kind: kind,
                                    // A switch is off until it's on: that's an answer, not a missing one.
                                    initial: property["default"].flatMap { $0 == .null ? nil : $0 } ?? (kind == .toggle ? false : nil)))
            }
        default:
            return nil
        }
    }

    private static func kind(_ p: JSONValue) -> Kind? {
        func int(_ key: String) -> Int? { p[key]?.doubleValue.flatMap { Int(exactly: $0) } }
        switch p["type"]?.stringValue {
        case "string":
            if let choices = choices(p) { return .choice(choices) }
            return .text(minLength: int("minLength"), maxLength: int("maxLength"))
        case "integer", "number":
            return .number(integer: p["type"] == "integer", minimum: p["minimum"]?.doubleValue, maximum: p["maximum"]?.doubleValue)
        case "boolean":
            return .toggle
        case "array":
            return p["items"].flatMap(choices).map { .choices($0, minimum: int("minItems"), maximum: int("maxItems")) }
        default:
            return nil
        }
    }

    /// `enum`, with titles in `enumNames` (older servers), or `oneOf`/`anyOf` with `const` and `title`.
    private static func choices(_ p: JSONValue) -> [Choice]? {
        if let values = p["enum"]?.arrayValue?.compactMap(\.stringValue) {
            let names = p["enumNames"]?.arrayValue?.compactMap(\.stringValue) ?? []
            return values.enumerated().map { Choice(value: $1, title: names.count == values.count ? names[$0] : $1) }
        }
        return (p["oneOf"] ?? p["anyOf"])?.arrayValue?.compactMap { c in
            c["const"]?.stringValue.map { Choice(value: $0, title: c["title"]?.stringValue ?? $0) }
        }
    }
}
