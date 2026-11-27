import AppCore
import Foundation
import Observation

/// The Attention state of one terminal Session, derived from its hook events (ADR 0029, 0030). Pure.
///
/// - `PermissionRequest` → needs you (one pending prompt per request).
/// - `PostToolUse` → removes the matching pending prompt (same tool name and input; else the oldest with
///   the same tool name; else a backup one); working once none is left.
/// - `Notification` `permission_prompt` → needs you, but only as a backup: ignored when this turn already
///   had a `PermissionRequest` (that one arrives first; the notification follows 5–10 s later).
/// - `Stop` → done, not reviewed. Clears pending prompts.
/// - `UserPromptSubmit` → working. Clears pending prompts (a denied prompt fires no `PostToolUse`).
/// - Anything else: no change.
public struct HookAttentionTracker: Sendable, Equatable {
    struct PendingPrompt: Sendable, Equatable {
        /// Nil for a backup prompt from `Notification` (it doesn't name the tool).
        var toolName: String?
        var toolInput: JSONValue?
    }

    public private(set) var state: AttentionState = .idle
    var pending: [PendingPrompt] = []
    var turnHadPermissionRequest = false

    public init() {}

    public var pendingPrompts: Int { pending.count }

    @discardableResult
    public mutating func apply(_ event: HookEvent) -> AttentionState {
        switch event.name {
        case .permissionRequest:
            pending.append(PendingPrompt(toolName: event.toolName, toolInput: event.toolInput))
            turnHadPermissionRequest = true
            state = .needsYou
        case .notification:
            if event.notificationType == "permission_prompt", !turnHadPermissionRequest, pending.isEmpty {
                pending.append(PendingPrompt(toolName: nil, toolInput: nil))
                state = .needsYou
            }
        case .postToolUse:
            let index = pending.firstIndex { $0.toolName == event.toolName && $0.toolInput == event.toolInput }
                ?? pending.firstIndex { $0.toolName == event.toolName }
                ?? pending.firstIndex { $0.toolName == nil }
            if let index { pending.remove(at: index) }
            state = pending.isEmpty ? .working : .needsYou
        case .stop:
            endTurn()
            state = .doneUnreviewed
        case .userPromptSubmit:
            endTurn()
            state = .working
        case .other:
            break
        }
        return state
    }

    /// The user looked at the finished turn: done, not reviewed → idle.
    public mutating func markReviewed() {
        if state == .doneUnreviewed { state = .idle }
    }

    /// The process ended: nothing can be pending or working any more. Done, not reviewed stays.
    public mutating func processEnded() {
        endTurn()
        if state != .doneUnreviewed { state = .idle }
    }

    private mutating func endTurn() {
        pending = []
        turnHadPermissionRequest = false
    }
}

/// Attention states of terminal Sessions, fed by the hook socket. The UI reads `attention`; each
/// `EmbeddedTerminalRunner` subscribes to its own Session's events. One per app.
@MainActor
@Observable
public final class TerminalAttentionCenter {
    /// Sessions with a known state. Absent means idle.
    public private(set) var attention: [SessionID: AttentionState] = [:]
    /// Hook events whose Marker matched no registered Runner (for example after the app restarted while a
    /// hook was in flight). Counted for diagnostics only.
    public private(set) var unattributedEvents = 0

    /// The `--settings` JSON for terminal spawns. Nil when no socket is set up (no hooks are injected).
    public let hookSettings: TerminalHookSettings?

    @ObservationIgnored private var trackers: [SessionID: HookAttentionTracker] = [:]
    @ObservationIgnored private var subscribers: [SessionID: (HookEvent, AttentionState) -> Void] = [:]
    @ObservationIgnored private var listener: HookListener?
    @ObservationIgnored private var consumeTask: Task<Void, Never>?

    /// Without a listener: events are fed through `receive` (tests, or no hooks at all).
    public init(hookSettings: TerminalHookSettings? = nil) {
        self.hookSettings = hookSettings
    }

    /// Starts `listener` and consumes its events. Hooks are injected with its socket.
    public init(listener: HookListener) throws {
        hookSettings = try TerminalHookSettings(socketURL: listener.socketURL)
        try listener.start()
        self.listener = listener
        consumeTask = Task { [weak self] in
            for await event in listener.events { self?.receive(event) }
        }
    }

    isolated deinit {
        consumeTask?.cancel()
        listener?.stop()
    }

    public func state(of session: SessionID) -> AttentionState { attention[session] ?? .idle }

    /// Applies one hook event to its Session (by Marker) and tells that Session's Runner.
    public func receive(_ event: HookEvent) {
        var tracker = trackers[event.session] ?? HookAttentionTracker()
        let state = tracker.apply(event)
        trackers[event.session] = tracker
        set(state, for: event.session)
        if let subscriber = subscribers[event.session] { subscriber(event, state) } else { unattributedEvents += 1 }
    }

    /// The user reviewed the Session: done, not reviewed → idle.
    public func markReviewed(_ session: SessionID) {
        guard var tracker = trackers[session] else { return }
        tracker.markReviewed()
        trackers[session] = tracker
        set(tracker.state, for: session)
    }

    // MARK: - Runners

    func subscribe(_ session: SessionID, _ handler: @escaping (HookEvent, AttentionState) -> Void) {
        subscribers[session] = handler
    }

    /// The Session's process ended: unsubscribe; needs you and working become idle.
    func processEnded(_ session: SessionID) {
        subscribers[session] = nil
        var tracker = trackers[session] ?? HookAttentionTracker()
        tracker.processEnded()
        trackers[session] = tracker
        set(tracker.state, for: session)
    }

    private func set(_ state: AttentionState, for session: SessionID) {
        let new: AttentionState? = state == .idle ? nil : state
        if attention[session] != new { attention[session] = new }
    }
}
