/// The agent program that runs a Session (glossary, "Harness"; ADR 0213). A Session keeps its harness for good. The raw
/// value is stored in the index.
public enum Harness: String, Sendable, Codable, CaseIterable, Identifiable {
    case claudeCode = "claude-code"
    case codex

    public var id: String { rawValue }

    /// Its name in the UI.
    public var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        }
    }

    /// Who the user talks to, in sentences ("Message Claude").
    public var agentName: String {
        switch self {
        case .claudeCode: "Claude"
        case .codex: "Codex"
        }
    }
}
