import AppCore
import Foundation

/// The editor's Add form (ADR 0130), turned into the JSON `claude mcp add-json` takes.
public struct MCPServerDraft: Sendable, Equatable {
    public enum Transport: String, Sendable, CaseIterable { case stdio, http, sse }

    public var name = ""
    public var scope: MCPServer.Scope = .local
    public var transport: Transport = .stdio
    /// stdio: the command line (`npx -y @org/server --flag`), split like a shell would on spaces and quotes.
    public var commandLine = ""
    /// http / sse: the server's URL.
    public var url = ""
    /// stdio: `KEY=value` per line. http / sse: `Header: value` per line.
    public var pairs = ""

    public init() {}

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case name, command, url, pair(String)
        public var description: String {
            switch self {
            case .name: "Use a name of letters, digits, dashes, underscores or dots."
            case .command: "Enter the command that starts the server."
            case .url: "Enter the server's http or https URL."
            case .pair(let line): "Can't read “\(line)”."
            }
        }
    }

    /// The server definition, or what's wrong with the form.
    public func config() throws(Problem) -> JSONValue {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0)) })
        else { throw .name }
        switch transport {
        case .stdio:
            let words = Self.split(commandLine)
            guard let command = words.first else { throw .command }
            var out: [String: JSONValue] = ["type": "stdio", "command": .string(command),
                                            "args": .array(words.dropFirst().map { .string($0) })]
            let env = try Self.pairs(pairs, separator: "=")
            if !env.isEmpty { out["env"] = .object(env.mapValues { .string($0) }) }
            return .object(out)
        case .http, .sse:
            let trimmed = url.trimmingCharacters(in: .whitespaces)
            guard let u = URL(string: trimmed), let s = u.scheme?.lowercased(), s == "http" || s == "https", u.host != nil
            else { throw .url }
            var out: [String: JSONValue] = ["type": .string(transport.rawValue), "url": .string(trimmed)]
            let headers = try Self.pairs(pairs, separator: ":")
            if !headers.isEmpty { out["headers"] = .object(headers.mapValues { .string($0) }) }
            return .object(out)
        }
    }

    public var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

    static func pairs(_ text: String, separator: Character) throws(Problem) -> [String: String] {
        var out: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            guard let i = line.firstIndex(of: separator) else { throw .pair(line) }
            let key = line[..<i].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { throw .pair(line) }
            out[key] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    /// Splits on whitespace; single and double quotes group, a backslash escapes the next character.
    static func split(_ line: String) -> [String] {
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        var escape = false
        for c in line {
            if escape { current.append(c); escape = false; inWord = true; continue }
            if c == "\\" && quote != "'" { escape = true; continue }
            if let q = quote {
                if c == q { quote = nil } else { current.append(c) }
                continue
            }
            if c == "\"" || c == "'" { quote = c; inWord = true; continue }
            if c.isWhitespace {
                if inWord { words.append(current); current = ""; inWord = false }
                continue
            }
            current.append(c)
            inWord = true
        }
        if inWord { words.append(current) }
        return words
    }
}

extension MCPServer {
    /// What the editor shows about the definition without its secrets: the command, or the URL without its
    /// query, and the names (never the values) of its environment variables or headers.
    public var summary: (target: String, keys: [String]) {
        switch transport {
        case "stdio":
            let words = [config["command"]?.stringValue ?? ""] + (config["args"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            return (words.joined(separator: " "), (config["env"]?.objectValue ?? [:]).keys.sorted())
        default:
            var target = config["url"]?.stringValue ?? ""
            if var parts = URLComponents(string: target) { parts.query = nil; parts.user = nil; parts.password = nil; target = parts.string ?? target }
            return (target, (config["headers"]?.objectValue ?? [:]).keys.sorted())
        }
    }
}
