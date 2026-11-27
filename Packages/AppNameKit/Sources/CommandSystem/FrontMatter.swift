import Foundation

/// Lenient reader for the YAML-ish front matter of command and skill files. Only top-level `key: value`
/// pairs are kept; quoted strings and `>` / `|` block scalars are understood, nested maps and lists are
/// skipped. Anything it can't make sense of is ignored, never an error.
public struct FrontMatter: Sendable, Hashable {
    public var fields: [String: String]
    /// Text after the closing `---` (the whole text if there's no front matter).
    public var body: String

    public init(fields: [String: String] = [:], body: String) {
        self.fields = fields
        self.body = body
    }

    public subscript(key: String) -> String? { fields[key] }

    /// `true`/`yes`/`on` and `false`/`no`/`off`, case-insensitive; anything else is nil.
    public func bool(_ key: String) -> Bool? {
        switch fields[key]?.lowercased() {
        case "true", "yes", "on": true
        case "false", "no", "off": false
        default: nil
        }
    }

    /// The first non-empty body line, trimmed.
    public var firstBodyLine: String? {
        body.split(whereSeparator: \.isNewline)
            .lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }

    public static func parse(_ text: String) -> FrontMatter {
        var text = text
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---",
              let close = lines.dropFirst().firstIndex(where: {
                  let t = $0.trimmingCharacters(in: .whitespaces)
                  return t == "---" || t == "..."
              })
        else { return FrontMatter(body: text) }

        var fields: [String: String] = [:]
        let header = Array(lines[1..<close])
        var i = 0
        while i < header.count {
            let line = header[i]
            i += 1
            guard let first = line.first, !first.isWhitespace, first != "#", first != "-",
                  let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // Indented continuation lines: a block scalar's text, or a nested map/list we skip.
            var continuation: [String] = []
            while i < header.count, header[i].first.map({ $0.isWhitespace }) ?? true {
                continuation.append(header[i].trimmingCharacters(in: .whitespaces))
                i += 1
            }
            if let indicator = value.first, indicator == ">" || indicator == "|" {
                let parts = continuation.filter { !$0.isEmpty }
                value = parts.joined(separator: indicator == ">" ? " " : "\n")
            } else if value.isEmpty {
                continue // a nested map or list
            } else {
                value = unquote(stripComment(value))
            }
            if !key.isEmpty { fields[key] = value }
        }
        let body = lines[(close + 1)...].joined(separator: "\n")
        return FrontMatter(fields: fields, body: body)
    }

    private static func stripComment(_ value: String) -> String {
        guard let first = value.first, first != "\"", first != "'",
              let hash = value.range(of: " #") else { return value }
        return value[..<hash.lowerBound].trimmingCharacters(in: .whitespaces)
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2, let q = value.first, q == "\"" || q == "'", value.last == q else { return value }
        let inner = String(value.dropFirst().dropLast())
        return q == "'"
            ? inner.replacingOccurrences(of: "''", with: "'")
            : inner.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
    }
}
