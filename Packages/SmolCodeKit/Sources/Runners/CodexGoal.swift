import Foundation

/// The goal being worked on (ADR 0226): how it stands, whether it goes on after a turn, and why it ended. Codex starts its turns itself, the next
/// right when one ends. What is asked of Codex and what becomes of the turn is the runner's.
struct CodexGoal {
    /// Codex's word for how it stands: with anything but `active` no other turn starts.
    private var status = "active"
    /// Codex took it as active. Until then what comes says how the thread's goal stood before: told after each `thread/resume`.
    private var isSet = false
    /// Turns in a row without a tool call, and whether this one had any.
    private var idleTurns = 0, usedTool = false
    /// Why it's being halted from here.
    private(set) var halt: GoalEnd?
    /// Its turn goes too, also one that starts while the halt is on its way.
    private(set) var stopsTurn = false

    enum Next: Equatable {
        case goesOn
        /// Too many turns only talked. One more may start before the pause gets there; it finishes.
        case goesOnUntilPaused
        /// `pauses`: stopped or refused, the goal is still active to Codex, and the next message would set it off again.
        case isOver(pauses: Bool)
    }

    mutating func wasSet() { isSet = true }
    mutating func userSpoke() { idleTurns = 0 }
    mutating func toolWasUsed() { usedTool = true }

    /// The first reason stays.
    mutating func halts(_ end: GoalEnd, stopsTurn: Bool) {
        if halt == nil { halt = end }
        if stopsTurn { self.stopsTurn = true }
    }

    /// Whatever it was being halted for.
    mutating func fails(_ why: String) { halt = .failed(why) }

    /// Codex says how it stands. Whether that ends it.
    mutating func changed(to status: String) -> Bool {
        if status == "active" { isSet = true }
        guard isSet || halt != nil else { return false }
        self.status = status
        return status != "active"
    }

    mutating func cleared() { if halt == nil { status = "cleared" } }

    mutating func turnEnded(_ turn: String) -> Next {
        idleTurns = usedTool ? 0 : idleTurns + 1
        usedTool = false
        guard status == "active" else { return .isOver(pauses: false) }
        guard turn == "completed" else { return .isOver(pauses: halt == nil) }
        return idleTurns >= GoalEnd.idleTurnLimit && halt == nil ? .goesOnUntilPaused : .goesOn
    }

    /// `turn`: the status of the turn it ended with; nil between turns.
    func end(after turn: String?, error: String?) -> GoalEnd {
        switch status {
        case "complete": .met
        case "usageLimited": .usageLimit
        case "blocked": turn == "failed" ? .failed(error) : .blocked
        default: halt ?? (turn == "failed" ? .failed(error) : .stopped)
        }
    }
}
