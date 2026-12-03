import AppCore

/// Builds a child's environment: strips inherited Claude Code variables, then adds the Marker.
///
/// `CLAUDE_CONFIG_DIR` is stripped too: which config folder a child uses is the Account's choice, passed in
/// `added` (ADR 0109), never whatever the shell that started the app had.
///
/// A `claude` started from inside another Claude Code session inherits these and, for example, turns
/// transcript saving off (docs/architecture/cli-facts.md, "Persistence timing and Strategy switching").
public enum SpawnEnvironment {
    /// Exact names that are removed.
    public static let strippedNames: Set<String> = ["CLAUDECODE", "CLAUDE_PID", "CLAUDE_EFFORT", "AI_AGENT", ClaudeConfigFolder.environmentKey]
    /// Name prefixes that are removed.
    public static let strippedPrefixes: [String] = ["CLAUDE_CODE_"]

    public static func isStripped(_ name: String) -> Bool {
        strippedNames.contains(name) || strippedPrefixes.contains { name.hasPrefix($0) }
    }

    public static func child(of base: [String: String], session: SessionID, added: [String: String] = [:]) -> [String: String] {
        var env = base.filter { !isStripped($0.key) }.merging(added) { $1 }
        env[AppIdentity.sessionMarkerEnvironmentKey] = session.rawValue
        return env
    }
}
