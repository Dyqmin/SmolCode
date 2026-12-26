/// What a Codex line says of a goal; Claude Code has it as messages (`GoalFeedback`).
public enum GoalLine: Sendable, Equatable, Hashable {
    /// Active, by the user. `id`: the same for a goal that goes on.
    case active(id: String, objective: String)
    case turn
}
