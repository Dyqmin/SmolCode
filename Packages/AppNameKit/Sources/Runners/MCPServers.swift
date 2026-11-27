import AppCore
import Foundation

/// An MCP server the user has configured, as the CLI would load it for a folder (cli-facts, "MCP servers").
public struct MCPServer: Sendable, Equatable, Identifiable {
    public enum Scope: String, Sendable, Codable { case user, local, project }
    public var name: String
    public var scope: Scope
    /// The server's definition, verbatim (it can hold secrets in `env` or `headers`; never log it).
    public var config: JSONValue
    public var id: String { name }
}

/// Which MCP servers a Session runs with (M2 step 31). `all` adds no flags: the CLI loads what it would
/// anyway, plugin servers included.
public enum MCPSelection: Sendable, Equatable, Codable {
    case all
    case none
    case only([String])

    /// Flags for a spawn. The config goes inline (no file with secrets at rest) and `--strict-mcp-config`
    /// follows it directly, which also ends the variadic `--mcp-config` before any positional prompt.
    public func arguments(servers: [MCPServer]) -> [String] {
        let chosen: [String: JSONValue]
        switch self {
        case .all: return []
        case .none: chosen = [:]
        case .only(let names):
            let wanted = Set(names)
            chosen = Dictionary(servers.filter { wanted.contains($0.name) }.map { ($0.name, $0.config) },
                                uniquingKeysWith: { first, _ in first })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = (try? encoder.encode(JSONValue.object(["mcpServers": .object(chosen)])))
            .map { String(decoding: $0, as: UTF8.self) } ?? #"{"mcpServers":{}}"#
        return ["--mcp-config", json, "--strict-mcp-config"]
    }
}

/// Reads MCP server definitions from the user's config files. Read-only (principle 2).
///
/// - user scope: `~/.claude.json` → `mcpServers`
/// - local scope: `~/.claude.json` → `projects[<folder>].mcpServers`
/// - project scope: `<folder or an ancestor>/.mcp.json` → `mcpServers`, minus the folder's
///   `disabledMcpjsonServers`
///
/// Plugin servers aren't listed: their definitions use `${CLAUDE_PLUGIN_ROOT}`, which only the CLI expands,
/// so they can't be passed through `--mcp-config`. Choosing specific servers therefore leaves them out.
public enum MCPDiscovery {
    public static func servers(claudeJSON: URL, folder: URL) -> [MCPServer] {
        let root = (try? Data(contentsOf: claudeJSON)).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        let path = folder.standardizedFileURL.path
        let project = root?["projects"]?[path]
        var out: [MCPServer] = []
        var seen = Set<String>()
        func add(_ servers: JSONValue?, _ scope: MCPServer.Scope, skipping skip: Set<String> = []) {
            for (name, config) in (servers?.objectValue ?? [:]).sorted(by: { $0.key < $1.key })
            where !seen.contains(name) && !skip.contains(name) {
                seen.insert(name)
                out.append(MCPServer(name: name, scope: scope, config: config))
            }
        }
        // Same precedence as the CLI: local over project over user.
        add(project?["mcpServers"], .local)
        let disabled = Set((project?["disabledMcpjsonServers"]?.arrayValue ?? []).compactMap(\.stringValue))
        var dir = folder.standardizedFileURL
        while true {
            let file = dir.appending(path: ".mcp.json")
            if let data = try? Data(contentsOf: file), let json = try? JSONDecoder().decode(JSONValue.self, from: data) {
                add(json["mcpServers"], .project, skipping: disabled)
                break
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        add(root?["mcpServers"], .user)
        return out
    }
}
