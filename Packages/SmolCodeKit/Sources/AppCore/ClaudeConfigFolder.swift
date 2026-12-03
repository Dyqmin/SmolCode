import Foundation

/// One CLI config folder: where an Account's login, transcripts and settings live (ADR 0109). `path == nil`
/// is the default, `~/.claude`, with `CLAUDE_CONFIG_DIR` unset; that is not the same as setting the variable
/// to `~/.claude` (the CLI keeps the login per path string; cli-facts, "Config folders and accounts").
/// The app reads these folders and never writes them.
public struct ClaudeConfigFolder: Sendable, Hashable {
    public static let environmentKey = "CLAUDE_CONFIG_DIR"

    /// Exactly what is passed as `CLAUDE_CONFIG_DIR`: absolute, spelled as the user picked it.
    public var path: String?
    /// The user's home folder; injected by tests.
    public var home: URL

    public init(path: String?, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.path = path
        self.home = home
    }

    public static var `default`: ClaudeConfigFolder { ClaudeConfigFolder(path: nil) }

    public var isDefault: Bool { path == nil }

    public var folder: URL {
        path.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? home.appending(path: ".claude", directoryHint: .isDirectory)
    }
    /// Transcripts: `<folder>/projects/<encoded cwd>/<id>.jsonl`.
    public var projects: URL { folder.appending(path: "projects", directoryHint: .isDirectory) }
    /// The CLI's live-session registry (`<pid>.json`).
    public var liveSessions: URL { folder.appending(path: "sessions", directoryHint: .isDirectory) }
    /// The CLI's own config file: `~/.claude.json` beside the default folder, inside any other.
    public var claudeJSON: URL { path == nil ? home.appending(path: ".claude.json") : folder.appending(path: ".claude.json") }

    /// What a child gets on top of its scrubbed environment (which never carries an inherited
    /// `CLAUDE_CONFIG_DIR`, see `SpawnEnvironment`).
    public var environment: [String: String] { path.map { [Self.environmentKey: $0] } ?? [:] }

    /// A folder path as it will be stored: `~` expanded (the CLI doesn't expand it) and nothing else changed,
    /// so the string stays the one the user picked. Nil when it isn't absolute.
    public static func storedPath(_ typed: String) -> String? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        // Not `expandingTildeInPath`: it also drops a trailing slash, and the CLI keeps the string as given.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let expanded = trimmed == "~" ? home : trimmed.hasPrefix("~/") ? home + trimmed.dropFirst() : trimmed
        return expanded.hasPrefix("/") ? expanded : nil
    }
}
