import AppCore

/// What a tool call does, whatever the harness calls the tool. The names are ACP's `ToolKind` values, so an ACP agent's
/// kinds map one to one later (roadmap, "Codex trial").
public enum ToolKind: String, Sendable, CaseIterable {
    case read, edit, delete, move, search, execute, think, fetch
    case switchMode = "switch_mode"
    case other

    /// The kind of a Claude Code tool: its transcript names tools and has no kinds.
    public static func ofClaudeTool(_ name: String) -> ToolKind {
        switch name {
        case "Read": .read
        case "Edit", "MultiEdit", "Write", "NotebookEdit": .edit
        case "Bash": .execute
        case "Grep", "Glob": .search
        case "WebFetch": .fetch
        case "EnterPlanMode", "ExitPlanMode": .switchMode
        default: .other
        }
    }
}
