import AppCore
import Foundation
import Observation
import SwiftTerm

/// The Attention state of one terminal Session, from the root record the TUI reports through the Program
/// Status Protocol (OSC 7501, ADR 0164). Pure.
///
/// - `working` → working; `blocked` (any kind) → needs you; `done`, `error` → done, not reviewed.
/// - `idle`, a cleared record, or none → idle, except that done, not reviewed stays until reviewed.
public struct ProgramStatusTracker: Sendable, Equatable {
    public private(set) var state: AttentionState = .idle

    public init() {}

    /// Applies the terminal's current root record (nil when there is none).
    @discardableResult
    public mutating func apply(_ root: TerminalProgramStatusState?) -> AttentionState {
        switch root {
        case .working: state = .working
        case .blocked: state = .needsYou
        case .done, .error: state = .doneUnreviewed
        case .idle, nil: if state != .doneUnreviewed { state = .idle }
        }
        return state
    }

    /// The user looked at the finished turn: done, not reviewed → idle.
    public mutating func markReviewed() {
        if state == .doneUnreviewed { state = .idle }
    }

    /// The process ended: nothing can be waiting or working any more. Done, not reviewed stays.
    public mutating func processEnded() {
        if state != .doneUnreviewed { state = .idle }
    }
}

/// Attention states of terminal Sessions, fed by their Runners. The UI reads `attention`. One per app.
@MainActor
@Observable
public final class TerminalAttentionCenter {
    /// Sessions with a known state. Absent means idle.
    public private(set) var attention: [SessionID: AttentionState] = [:]

    @ObservationIgnored private var trackers: [SessionID: ProgramStatusTracker] = [:]

    public init() {}

    public func state(of session: SessionID) -> AttentionState { attention[session] ?? .idle }

    /// Applies the Session's current root record and returns its Attention state.
    @discardableResult
    public func receive(_ root: TerminalProgramStatusState?, for session: SessionID) -> AttentionState {
        update(session) { $0.apply(root) }
    }

    /// The user reviewed the Session: done, not reviewed → idle.
    public func markReviewed(_ session: SessionID) {
        guard trackers[session] != nil else { return }
        _ = update(session) { $0.markReviewed() }
    }

    /// The Session's process ended: needs you and working become idle.
    @discardableResult
    func processEnded(_ session: SessionID) -> AttentionState {
        update(session) { $0.processEnded() }
    }

    private func update(_ session: SessionID, _ change: (inout ProgramStatusTracker) -> Void) -> AttentionState {
        var tracker = trackers[session] ?? ProgramStatusTracker()
        change(&tracker)
        trackers[session] = tracker
        let new: AttentionState? = tracker.state == .idle ? nil : tracker.state
        if attention[session] != new { attention[session] = new }
        return tracker.state
    }
}
