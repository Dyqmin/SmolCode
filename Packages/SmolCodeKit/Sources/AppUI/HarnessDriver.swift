import AppCore

/// What a harness has that another may not. Known without a process, so the UI can adapt before one runs; what a running
/// one can do is in `StrategyCapabilities` (ADR 0222).
struct HarnessFeatures: OptionSet, Sendable, Hashable {
    let rawValue: Int

    /// `/name` in the composer runs a command; without it, it's text like any other.
    static let slashCommands = Self(rawValue: 1 << 0)
    /// Its TUI can take over a Session, in the embedded terminal.
    static let terminal = Self(rawValue: 1 << 1)
    /// A Session can be followed from the phone or the web (ADR 0064).
    static let remoteControl = Self(rawValue: 1 << 2)
    /// A rewind can undo the agent's file changes too.
    static let restoresFiles = Self(rawValue: 1 << 3)
    /// A mode picked while a turn runs applies to that turn; without it, from the next one.
    static let changesModeDuringTurn = Self(rawValue: 1 << 4)
    /// How long the prompt cache lasts is known, so its timer is shown.
    static let cacheTimer = Self(rawValue: 1 << 5)
    /// Its MCP servers are set up in the app.
    static let mcpSettings = Self(rawValue: 1 << 6)
    /// It's certain when another process runs a Session, so the composer can close for it. Without it that's only
    /// guessed (read-model.md), and sending says it.
    static let knowsOtherProcesses = Self(rawValue: 1 << 7)
}

/// Everything that differs between harnesses, one implementation each (ADR 0222). No default implementations: a new harness
/// has to answer every question here before it compiles.
@MainActor
protocol HarnessDriver {
    var features: HarnessFeatures { get }
}

struct ClaudeDriver: HarnessDriver {
    let features: HarnessFeatures = [.slashCommands, .terminal, .remoteControl, .restoresFiles, .changesModeDuringTurn, .cacheTimer,
                                     .mcpSettings, .knowsOtherProcesses]
}

struct CodexDriver: HarnessDriver {
    let features: HarnessFeatures = []
}

extension AppModel {
    /// The registry: the one place that goes from a harness to its driver.
    func driver(_ harness: Harness) -> any HarnessDriver {
        switch harness {
        case .claudeCode: ClaudeDriver()
        case .codex: CodexDriver()
        }
    }

    /// Whether the Session's harness has `feature`. False without a Session.
    func has(_ feature: HarnessFeatures, _ id: SessionID?) -> Bool {
        id.map { driver(harness(of: $0)).features.contains(feature) } ?? false
    }
}
