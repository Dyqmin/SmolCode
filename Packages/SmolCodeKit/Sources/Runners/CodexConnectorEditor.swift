import AppCore
import Foundation

/// Adds and removes the user's own MCP servers (ADR 0229). Codex writes its `config.toml` and keeps the rest of it as it was; the version
/// read just before makes it refuse when something else has written meanwhile. Each returns the folder's servers afterwards.
@MainActor
public enum CodexConnectorEditor {
    /// `config`: as `MCPServerDraft` makes it. `taken`: names the config doesn't list, such as plugins' servers.
    public static func add(_ name: String, _ config: JSONValue, taken: [String], in folder: URL, launcher: any CodexLaunching) async throws -> [MCPServer] {
        try await change(name, in: folder, launcher) { now in
            guard now.effective[name] == nil, now.user[name] == nil, now.untrusted[name] == nil, !taken.contains(name) else {
                throw MCPConfigCommand.Failure(message: "There's already a server named \(name).")
            }
            return entry(config)
        }
    }

    public static func remove(_ name: String, in folder: URL, launcher: any CodexLaunching) async throws -> [MCPServer] {
        try await change(name, in: folder, launcher) { now in
            guard now.user[name] != nil else { throw MCPConfigCommand.Failure(message: "\(name) isn't in your own config.") }
            // What's left of it would keep Codex from starting here.
            guard !now.onlyChangedByProject(name) else {
                throw MCPConfigCommand.Failure(message: "This repo's .codex/config.toml changes \(name). Remove it there first, or Codex can't start in this folder.")
            }
            return .null
        }
    }

    private static func change(_ name: String, in folder: URL, _ launcher: any CodexLaunching,
                               _ value: (CodexConnectorConfig) throws -> JSONValue) async throws -> [MCPServer] {
        let helper = try await CodexHelper.start(launcher, cwd: folder)
        do {
            let now = try await helper.connectorConfig(in: folder)
            var fields: [String: JSONValue] = ["keyPath": .string("mcp_servers." + quoted(name)), "value": try value(now), "mergeStrategy": "replace"]
            fields["expectedVersion"] = now.version.map(JSONValue.string)
            _ = try await helper.request("config/value/write", fields)
            let servers = try await helper.connectorConfig(in: folder).servers
            await helper.stop()
            return servers
        } catch {
            await helper.stop()
            // Its own words, without the request's name.
            throw (error as? CodexError).map { MCPConfigCommand.Failure(message: $0.message) } ?? error
        }
    }

    /// A TOML key: a name may have dots.
    static func quoted(_ name: String) -> String {
        "\"" + name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The draft in Codex's words. It takes no `null`s.
    static func entry(_ config: JSONValue) -> JSONValue {
        var out: [String: JSONValue] = [:]
        for (key, own) in [("command", "command"), ("args", "args"), ("env", "env"), ("url", "url"), ("headers", "http_headers")] { out[own] = config[key] }
        return .object(out)
    }
}
