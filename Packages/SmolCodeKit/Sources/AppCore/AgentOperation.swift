/// Something an agent does with a whole conversation, which isn't a message to it. Each Runner knows how its harness is asked.
public enum AgentOperation: Sendable, Hashable {
    /// Summarize the conversation to free context.
    case compact
    /// Review code: what the instructions say, else the uncommitted changes.
    case review
}

/// What git knows that a review can be of, instead of what words describe.
public enum ReviewTarget: Sendable, Hashable {
    /// The changes since this branch, or any other ref.
    case against(String)
    case commit(String)

    public var name: String { switch self { case .against(let name), .commit(let name): name } }

    /// `against <ref>` or `commit <sha>`, and nothing more. Only a guess until git knows the name: "commit messages" is one too.
    public init?(_ words: String) {
        let parts = words.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0].lowercased() {
        case "against": self = .against(parts[1])
        case "commit": self = .commit(parts[1])
        default: return nil
        }
    }
}
