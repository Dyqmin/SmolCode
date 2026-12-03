import Foundation

/// Environment variables that give the CLI a login or provider of their own, winning over every Account's
/// stored login (ADR 0109; cli-facts, "Config folders and accounts"). They pass through to children like the
/// terminal would, and the app says when one is set instead of hiding it.
public enum CredentialEnvironment {
    public static let names: [String] = [
        "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN",
        "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX",
    ]

    /// The ones set in `environment`, in `names` order. A provider switch counts only when on: the CLI ignores
    /// an empty value and `0` (checked against 2.1.336).
    public static func active(in environment: [String: String]) -> [String] {
        names.filter { name in
            guard let value = environment[name]?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return false }
            if name.hasPrefix("CLAUDE_CODE_USE_") { return !["0", "false", "no", "off"].contains(value.lowercased()) }
            return true
        }
    }
}
