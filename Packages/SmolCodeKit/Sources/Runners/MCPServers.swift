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

    public init(name: String, scope: Scope, config: JSONValue) {
        self.name = name
        self.scope = scope
        self.config = config
    }

    /// The permission rule that matches every tool of a server: `mcp__` plus the name with each character
    /// outside `[A-Za-z0-9_-]` as `_` (cli-facts: `claude.ai Atlassian` → `mcp__claude_ai_Atlassian`).
    public static func toolPattern(_ name: String) -> String {
        "mcp__" + String(name.unicodeScalars.map { scalar -> Character in
            let ok = scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-")
            return ok ? Character(scalar) : "_"
        })
    }

    /// How the server is reached, for the editor: `stdio` (a command), `http`, `sse`.
    public var transport: String {
        config["type"]?.stringValue ?? (config["url"] != nil ? "http" : "stdio")
    }
}

/// The parts of an MCP tool's name, `mcp__<server>__<tool>` (the server normalized, cli-facts), for showing
/// where a tool comes from. The server's original spelling can't be recovered exactly; this is for display.
public struct MCPToolName: Sendable, Equatable {
    /// The server as shown: `claude_ai_Atlassian` → `Atlassian`, `plugin_design_asana` → `design asana`.
    public var server: String
    /// A claude.ai connector (`claude_ai_` prefix).
    public var isClaudeAI: Bool
    public var tool: String

    public init?(_ toolName: String) {
        guard toolName.hasPrefix("mcp__") else { return nil }
        let rest = toolName.dropFirst("mcp__".count)
        guard let sep = rest.range(of: "__") else { return nil }
        var raw = String(rest[..<sep.lowerBound])
        tool = String(rest[sep.upperBound...])
        guard !raw.isEmpty, !tool.isEmpty else { return nil }
        isClaudeAI = raw.hasPrefix("claude_ai_")
        if isClaudeAI { raw.removeFirst("claude_ai_".count) } else if raw.hasPrefix("plugin_") { raw.removeFirst("plugin_".count) }
        server = raw.replacingOccurrences(of: "_", with: " ")
    }

    /// "Atlassian (claude.ai)" or the server.
    public var serverLabel: String { isClaudeAI ? server + " (claude.ai)" : server }
}

/// A server as a running `claude` reports it (`mcp_status`, cli-facts). Built from the reply without its
/// `config`, which can hold secrets.
public struct MCPServerStatus: Sendable, Equatable, Identifiable, Codable {
    public enum State: Sendable, Equatable, Codable {
        case connected, failed, needsAuth, pending, disabled
        case other(String)

        /// The CLI's word (`needs-auth`), so stored statuses read back whatever this enum becomes.
        public var raw: String {
            switch self {
            case .connected: "connected"
            case .failed: "failed"
            case .needsAuth: "needs-auth"
            case .pending: "pending"
            case .disabled: "disabled"
            case .other(let s): s
            }
        }

        public init(from decoder: Decoder) throws { self.init(try decoder.singleValueContainer().decode(String.self)) }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(raw)
        }

        init(_ raw: String) {
            switch raw {
            case "connected": self = .connected
            case "failed": self = .failed
            case "needs-auth": self = .needsAuth
            case "pending": self = .pending
            case "disabled": self = .disabled
            default: self = .other(raw)
            }
        }
    }

    /// Where a server comes from, for the popover's grouping and what the app can do with it.
    public enum Origin: Sendable, Equatable, Codable {
        /// `~/.claude.json` or `.mcp.json` (user, local, project scope).
        case config
        case plugin
        /// A claude.ai connector (`claudeai-proxy`): signed in and managed on claude.ai.
        case claudeAI
        case other(String)
    }

    public var name: String
    public var state: State
    public var origin: Origin
    /// `scope` as the CLI gives it (`user`, `local`, `project`, `dynamic`, `claudeai`, `managed`, …).
    public var scope: String?
    public var error: String?
    /// For example `CLIENT_REGISTRATION_UNAVAILABLE`: signing in can't work.
    public var errorCode: String?
    /// The server's tools (when connected), in the CLI's order.
    public var tools: [MCPTool]
    public var toolCount: Int { tools.count }
    /// An HTTP or SSE server's URL without its query or user info (`https://mcp.atlassian.com/v1/mcp`; for a
    /// claude.ai connector, the connector's own URL). Nil for stdio. The rest of the config can hold secrets.
    public var address: String?
    /// A claude.ai connector that was never signed in (`neverConnected`).
    public var neverConnected: Bool
    public var id: String { name }

    public var host: String? { address.flatMap { URL(string: $0)?.host() } }

    public init(name: String, state: State, origin: Origin, scope: String? = nil, error: String? = nil,
                errorCode: String? = nil, tools: [MCPTool] = [], address: String? = nil, neverConnected: Bool = false) {
        self.name = name
        self.state = state
        self.origin = origin
        self.scope = scope
        self.error = error
        self.errorCode = errorCode
        self.tools = tools
        self.address = address
        self.neverConnected = neverConnected
    }

    /// A URL with its query, fragment and user info dropped.
    static func address(_ url: String?) -> String? {
        guard let url, var parts = URLComponents(string: url), parts.host != nil else { return nil }
        parts.query = nil; parts.fragment = nil; parts.user = nil; parts.password = nil
        return parts.string
    }

    /// The name people know: `claude.ai Claude Data` → `Claude Data`, `plugin:design:google calendar` →
    /// `Google Calendar`; config servers keep theirs.
    public var displayName: String {
        switch origin {
        case .claudeAI where name.hasPrefix("claude.ai "):
            return String(name.dropFirst("claude.ai ".count))
        case .plugin:
            let server = name.split(separator: ":", maxSplits: 2).last.map(String.init) ?? name
            return server.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        default:
            return name
        }
    }

    /// The plugin a plugin server comes with (`plugin:design:asana` → `Design`).
    public var pluginName: String? {
        guard origin == .plugin else { return nil }
        let parts = name.split(separator: ":", maxSplits: 2)
        guard parts.count == 3 else { return nil }
        return parts[1].prefix(1).uppercased() + parts[1].dropFirst()
    }

    /// A server Claude can't use now: it waits for a sign-in, or it failed. Such a server offers no tools, at most
    /// a sign-in stub (`authenticate`) that a headless Session can't finish.
    public var isUnavailable: Bool { state == .needsAuth || state == .failed }

    /// Whether `mcp_authenticate` can help: it needs a sign-in, and the auth server takes registrations.
    public var canSignIn: Bool { state == .needsAuth && errorCode != "CLIENT_REGISTRATION_UNAVAILABLE" }

    /// The rows of an `mcp_status` reply (lenient: a row without a name is skipped).
    public static func list(_ reply: JSONValue) -> [MCPServerStatus] {
        (reply["mcpServers"]?.arrayValue ?? []).compactMap { row in
            guard let name = row["name"]?.stringValue else { return nil }
            let source = row["source"]?.stringValue
            let scope = row["scope"]?.stringValue
            let origin: Origin = switch source ?? scope {
            case "plugin": .plugin
            case "claudeai": .claudeAI
            case "user", "local", "project", nil: .config
            case let s?: .other(s)
            }
            return MCPServerStatus(name: name, state: State(row["status"]?.stringValue ?? "unknown"), origin: origin,
                                   scope: scope, error: row["error"]?.stringValue,
                                   errorCode: row["error_code"]?.stringValue,
                                   tools: (row["tools"]?.arrayValue ?? []).compactMap(MCPTool.init),
                                   address: address(row["config"]?["url"]?.stringValue),
                                   neverConnected: row["neverConnected"]?.boolValue ?? false)
        }
    }
}

/// One tool of a connected server, as `mcp_status` lists it.
public struct MCPTool: Sendable, Equatable, Identifiable, Codable {
    public var name: String
    public var description: String?
    /// The server marks it read-only (`annotations.readOnly`); the rest are "interactive", as the desktop app
    /// groups them.
    public var readOnly: Bool
    public var id: String { name }

    public init(name: String, description: String? = nil, readOnly: Bool = false) {
        self.name = name
        self.description = description
        self.readOnly = readOnly
    }

    init?(_ json: JSONValue) {
        guard let name = json["name"]?.stringValue else { return nil }
        self.init(name: name, description: json["description"]?.stringValue,
                  readOnly: json["annotations"]?["readOnly"]?.boolValue ?? false)
    }

    /// The permission rule for this tool of `server` (`mcp__claude_ai_Atlassian__getJiraIssue`).
    public static func rule(server: String, tool: String) -> String { MCPServer.toolPattern(server) + "__" + tool }
}

/// When Claude may use an MCP tool, chosen in the MCP Servers sheet (ADR 0132). The app keeps it and passes it
/// at every spawn; nothing is written to Claude Code's settings.
public enum MCPToolPolicy: String, Sendable, Codable, CaseIterable {
    /// No flag: Claude Code's own settings and the Session's mode decide (in Manual, it asks).
    case ask
    /// `--allowedTools`: runs without asking.
    case allow
    /// `--disallowedTools`: removed from the Session.
    case block
}

/// The MCP part of a spawn's flags: one `--disallowedTools=` and one `--allowedTools=` argument, each a single
/// argument so it can't swallow a positional prompt (cli-facts).
public enum MCPLaunchRules {
    public static func arguments(deny: [String], allow: [String]) -> [String] {
        func unique(_ xs: [String]) -> [String] { var seen = Set<String>(); return xs.filter { seen.insert($0).inserted } }
        var out: [String] = []
        let d = unique(deny), a = unique(allow).filter { !d.contains($0) }
        if !d.isEmpty { out.append("--disallowedTools=" + d.joined(separator: ",")) }
        if !a.isEmpty { out.append("--allowedTools=" + a.joined(separator: ",")) }
        return out
    }
}

/// `mcp_authenticate`'s answer (hidden control request, cli-facts).
public struct MCPAuthStart: Sendable, Equatable {
    public var url: URL
    /// The CLI waits for the browser on a localhost port: keep its process alive until the server connects.
    /// False for claude.ai connectors, which finish on claude.ai and need an `mcp_reconnect` afterwards.
    public var callbackExpected: Bool

    public init(url: URL, callbackExpected: Bool) {
        self.url = url
        self.callbackExpected = callbackExpected
    }

    public init?(_ reply: JSONValue) {
        guard let s = reply["authUrl"]?.stringValue, let url = URL(string: s) else { return nil }
        self.init(url: url, callbackExpected: reply["callbackExpected"]?.boolValue ?? false)
    }
}

/// Which MCP servers a Session runs with (M2 step 31, ADR 0129). `all` adds no flags: the CLI loads what it
/// would anyway, plugin servers and claude.ai connectors included.
public enum MCPSelection: Sendable, Equatable, Codable {
    case all
    case none
    /// Only these config-file servers, under `--strict-mcp-config` (ADR 0093). Still decoded and honoured for
    /// choices stored before ADR 0129; the popover no longer makes it.
    case only([String])
    /// Everything loads, but these servers' tools are denied for the Session (`--disallowedTools mcp__<server>`,
    /// cli-facts "MCP status, sign-in and switches headless"). Works for plugin servers and claude.ai
    /// connectors too, and writes nothing.
    case excluding([String])

    /// Whether the server is switched on in this choice.
    public func includes(_ name: String) -> Bool {
        switch self {
        case .all: true
        case .none: false
        case .only(let names): names.contains(name)
        case .excluding(let names): !names.contains(name)
        }
    }

    /// The choice after flipping one server, given every server known for the folder. All on is `.all` again,
    /// all off is `.none`; anything between is `.excluding` the ones switched off.
    public func toggling(_ name: String, known: [String]) -> MCPSelection {
        var on = Set(known.filter(includes))
        if on.contains(name) { on.remove(name) } else { on.insert(name) }
        let off = known.filter { !on.contains($0) }
        if off.isEmpty { return .all }
        if on.isEmpty { return .none }
        return .excluding(off)
    }

    /// The servers this choice switches off by deny rule (`excluding`); `none` and `only` use
    /// `--strict-mcp-config` instead.
    public var excludedServers: [String] {
        if case .excluding(let names) = self { return names }
        return []
    }

    /// Flags for a spawn. The config goes inline (no file with secrets at rest) and `--strict-mcp-config`
    /// follows it directly, which also ends the variadic `--mcp-config` before any positional prompt.
    /// `--disallowedTools=<list>` (one argument) can't swallow a positional prompt either.
    public func arguments(servers: [MCPServer]) -> [String] {
        let chosen: [String: JSONValue]
        switch self {
        case .all: return []
        case .excluding(let names):
            guard !names.isEmpty else { return [] }
            return ["--disallowedTools=" + names.map(MCPServer.toolPattern).joined(separator: ",")]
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
    /// The settings files whose `disabledMcpjsonServers` reject project servers (cli-facts): the Account's
    /// `settings.json`, then the folder's `.claude/settings.json` and `.claude/settings.local.json`.
    public static func settingsFiles(configFolder: URL, folder: URL) -> [URL] {
        [configFolder.appending(path: "settings.json"),
         folder.appending(path: ".claude/settings.json"), folder.appending(path: ".claude/settings.local.json")]
    }

    public static func servers(claudeJSON: URL, folder: URL, settings: [URL] = []) -> [MCPServer] {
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
        // Rejected project servers: `~/.claude.json`'s project entry and every settings file (the CLI unions them;
        // `claude mcp get` says "Rejected (see disabledMcpjsonServers in settings)").
        var disabled = Set((project?["disabledMcpjsonServers"]?.arrayValue ?? []).compactMap(\.stringValue))
        for file in settings {
            guard let data = try? Data(contentsOf: file), let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { continue }
            disabled.formUnion((json["disabledMcpjsonServers"]?.arrayValue ?? []).compactMap(\.stringValue))
        }
        for dir in ancestors(of: path) {
            let file = URL(fileURLWithPath: dir).appending(path: ".mcp.json")
            if let data = try? Data(contentsOf: file), let json = try? JSONDecoder().decode(JSONValue.self, from: data) {
                add(json["mcpServers"], .project, skipping: disabled)
                break
            }
        }
        add(root?["mcpServers"], .user)
        return out
    }

    /// `path` and its parents up to `/`, as plain absolute paths. Always finite: walking `URL`s with
    /// `deletingLastPathComponent()` once looped forever on a folder URL from the open panel (memory grew
    /// by hundreds of MB a second, 2026-11-27).
    static func ancestors(of path: String) -> [String] {
        var components = (path as NSString).standardizingPath.split(separator: "/").map(String.init)
        guard path.hasPrefix("/") else { return [] }
        var out: [String] = []
        while true {
            out.append("/" + components.joined(separator: "/"))
            if components.isEmpty || out.count > 256 { break }
            components.removeLast()
        }
        return out
    }
}
