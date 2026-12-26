/// Something an agent does with a whole conversation, which isn't a message to it. Each Runner knows how its harness is asked.
public enum AgentOperation: Sendable, Hashable {
    /// Summarize the conversation to free context.
    case compact
    /// Review code: what the instructions say, else the uncommitted changes.
    case review
}
