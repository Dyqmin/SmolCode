/// The four Attention states (docs/product/principles.md). Only `needsYou` interrupts.
public enum AttentionState: String, Sendable, CaseIterable, Codable {
    case needsYou
    case working
    case doneUnreviewed
    case idle

    /// Text used for the tooltip, the session header and the accessibility label.
    public var label: String {
        switch self {
        case .needsYou: "Needs you"
        case .working: "Working"
        case .doneUnreviewed: "Done, not reviewed"
        case .idle: "Idle"
        }
    }
}
