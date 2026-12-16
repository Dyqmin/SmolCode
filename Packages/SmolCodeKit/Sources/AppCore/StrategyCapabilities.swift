/// What a Strategy can do. The UI adapts to these, never to the concrete Runner type.
public struct StrategyCapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let streamingDeltas  = Self(rawValue: 1 << 0)
    public static let nativeApprovals  = Self(rawValue: 1 << 1)
    public static let nativeComposer   = Self(rawValue: 1 << 2)
    public static let embeddedTerminal = Self(rawValue: 1 << 3)
    /// Remote Control can be turned on for a running process (ADR 0064).
    public static let remoteControl    = Self(rawValue: 1 << 4)
    /// The app serves its own tools to the process, the Next step card's `wrap_up` first (ADR 0142).
    public static let appTools         = Self(rawValue: 1 << 5)
    /// A prompt can carry images (`image` content blocks).
    public static let imageInput       = Self(rawValue: 1 << 6)
}

/// Runner lifecycle as seen by the UI.
public enum RunnerState: Sendable, Equatable {
    case idle
    case running
    case awaitingApproval
    case exited(status: Int32?)
}
