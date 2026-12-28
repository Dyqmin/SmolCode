import AppCore
import AppKit
import Foundation
import Observation
import Runners
import SessionIndex
@preconcurrency import UserNotifications

/// What the Attention state is read from, beside the parts `AttentionStore` holds. Asked each time, never copied: whoever reads a state inside
/// `withObservationTracking`, or in a view's body, observes the values behind these.
struct AttentionSignals {
    /// Headless Runners by Session.
    var runtimes: @MainActor () -> [SessionID: SessionRuntime]
    /// What programs in the app's terminals say; nil until one was opened.
    var terminalCenter: @MainActor () -> TerminalAttentionCenter?
    /// The Sessions with a terminal of the app's.
    var terminals: @MainActor () -> Set<SessionID>
    /// Whose first prompt is on its way to a process that's still starting.
    var starting: @MainActor () -> Set<SessionID>
    /// Its goal is paused until the user does something.
    var goalNeedsUser: @MainActor (SessionID) -> Bool
    /// The Sessions whose transcript has a plan to answer, and that have no Runner yet (a Runner's own plan is in its runtime).
    var foundPlans: @MainActor () -> Set<SessionID>
    /// Side chat → the Session it belongs to.
    var sideChatParents: @MainActor () -> [SessionID: SessionID]
    var selected: @MainActor () -> SessionID?
    /// The user is in the app. Not observable.
    var appIsActive: @MainActor () -> Bool = { NSApp?.isActive == true }
}

/// One Session's Attention state, for its sidebar row: written only when it changes, so a row is drawn again only for its own.
@MainActor @Observable
final class ShownAttention {
    fileprivate(set) var state: AttentionState
    fileprivate init(_ state: AttentionState) { self.state = state }
}

/// Which Sessions need the user, work or are done (principles.md, "Attention"; ADR 0016), and what follows from it: the sidebar's order, the
/// Dock badge, sounds and notifications.
@MainActor @Observable
final class AttentionStore {
    /// The Sessions that need you, as of the last `update`. Views that only show this read it, not the signals behind it,
    /// so they don't re-render on every change of those.
    private(set) var needsYou: Set<SessionID> = []
    /// Counts the times the sidebar's order changed. `ordered` reads it: positions and states aren't observed.
    private var sortGeneration = 0
    /// Every state but idle, as of the last `update`. The sidebar shows these, not the signals behind them.
    @ObservationIgnored private var states: [SessionID: AttentionState] = [:]
    @ObservationIgnored private var shown: [SessionID: ShownAttention] = [:]

    @ObservationIgnored let soundPlayer = AttentionSoundPlayer()
    @ObservationIgnored private var soundTracker = AttentionSoundTracker()
    /// Positions are frozen once seen: nothing reorders while you look. A Session moves only when its
    /// Attention state group changes, or when you re-sort on request.
    @ObservationIgnored private var frozenOrder: [String: Int] = [:]
    @ObservationIgnored private var topOrder = 0

    @ObservationIgnored private let store: SessionIndexStore
    @ObservationIgnored private let workspaces: WorkspaceStore
    @ObservationIgnored private let activity: ActivityMonitor
    @ObservationIgnored private let nested: NestedSessionsModel
    @ObservationIgnored private let signals: AttentionSignals

    init(store: SessionIndexStore, workspaces: WorkspaceStore, activity: ActivityMonitor, nested: NestedSessionsModel, signals: AttentionSignals) {
        self.store = store
        self.workspaces = workspaces
        self.activity = activity
        self.nested = nested
        self.signals = signals
    }

    // MARK: State

    /// The Session's Attention state from every signal: headless requests and turns, terminal program status
    /// (OSC 7501), and JSONL / registry activity for Sessions running elsewhere.
    func state(of id: SessionID) -> AttentionState {
        let rt = signals.runtimes()[id]
        let terminal = signals.terminalCenter()?.state(of: id) ?? .idle
        if waitsMidTurn(id) { return .needsYou }
        // A process run here says exactly when its turn ends; the CLI keeps appending to the JSONL for a few
        // seconds after, which the file signals would take for work (and then for a finish).
        let ownProcess = rt?.runner.isProcessRunning == true
        if rt?.isTurnActive == true || signals.starting().contains(id) || terminal == .working || (!ownProcess && activity.isWorking(id)) { return .working }
        // Its goal waits for the user (ADR 0226), until they looked.
        if signals.goalNeedsUser(id), rt?.unreviewed == true { return .needsYou }
        // The last turn stopped on a question only the user can answer (`wrap_up` with `blocked`, ADR 0144).
        if workspaces.sidebar.blocked.contains(id.rawValue) || asksAfterTurn(id) { return .needsYou }
        let done = rt?.unreviewed == true || terminal == .doneUnreviewed || (!ownProcess && activity.finished.contains(id))
        // What the user is looking at in the key window counts as reviewed.
        if done, !(id == signals.selected() && signals.appIsActive()) { return .doneUnreviewed }
        return .idle
    }

    /// A turn is still going: it runs, or it waits for an approval or a question mid-turn. Not a turn that ended
    /// blocked on the user's answer (ADR 0144): that one needs you too, but it's over, so its Next step card shows.
    func isTurnLive(_ id: SessionID) -> Bool {
        waitsMidTurn(id) || state(of: id) == .working
    }

    /// Something in a running turn waits for the user: an approval or question, here or in a side chat.
    private func waitsMidTurn(_ id: SessionID) -> Bool {
        let runtimes = signals.runtimes()
        if runtimes[id]?.waitsMidTurn == true || signals.terminalCenter()?.state(of: id) == .needsYou { return true }
        if nested.openOffer(of: id) != nil { return true }  // "New session / Do it here" (ADR 0205)
        // A side chat run here asks for approval through its Session (ADR 0074): it isn't in the sidebar.
        return signals.sideChatParents().contains { $0.value == id && runtimes[$0.key]?.waitsMidTurn == true }
    }

    /// The agent's question or proposed plan outlived its turn, here or in a side chat.
    private func asksAfterTurn(_ id: SessionID) -> Bool {
        let runtimes = signals.runtimes()
        return runtimes[id]?.question != nil || runtimes[id]?.plan != nil || signals.foundPlans().contains(id) || signals.sideChatParents().contains { $0.value == id && runtimes[$0.key]?.question != nil }
    }

    /// Sessions that may have a non-idle state (everything else is idle by construction).
    var candidates: Set<SessionID> {
        Set(signals.runtimes().keys).union(signals.terminalCenter()?.attention.keys.map { $0 } ?? []).union(activity.live.keys)
            .union(activity.writing).union(activity.reported.values.joined()).union(activity.finished)
            .union(workspaces.sidebar.blocked.map(SessionID.init)).union(signals.foundPlans())
    }

    /// `state(of:)` as of the last `update`. A view that reads it observes only this Session's state.
    func shownState(of id: SessionID) -> AttentionState {
        if let known = shown[id] { return known.state }
        let new = ShownAttention(states[id] ?? .idle)
        shown[id] = new
        return new.state
    }

    /// The states of all Sessions that aren't idle. Beside the candidates, those that only have an offer, a prompt on its way or a side chat.
    private func currentStates(_ candidates: Set<SessionID>) -> [SessionID: AttentionState] {
        let all = candidates.union(signals.starting()).union(nested.parentsWithOffer).union(signals.sideChatParents().values)
        return all.reduce(into: [:]) { states, id in
            let state = state(of: id)
            if state != .idle { states[id] = state }
        }
    }

    /// Tells the rows whose state changed, and the list if that moves one.
    private func show(_ new: [SessionID: AttentionState]) {
        guard new != states else { return }
        let old = states
        states = new
        let changed = Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }
        for id in changed {
            if let row = shown[id] { row.state = new[id] ?? .idle }
        }
        let moved = workspaces.sidebar.sections.contains { section in
            guard section.sessions.contains(where: { changed.contains($0.sessionID) }) else { return false }
            let before = sorted(section.sessions, by: old), after = sorted(section.sessions, by: new)
            // A fork or nested Session that moves stays where it is, under its own.
            return before != after && grouped(before).map(\.id) != grouped(after).map(\.id)
        }
        if moved { sortGeneration += 1 }
    }

    /// Clears "done, not reviewed" from every signal (only what changed is written).
    func markReviewed(_ id: SessionID) {
        let center = signals.terminalCenter(), rt = signals.runtimes()[id]
        if center?.state(of: id) == .doneUnreviewed { center?.markReviewed(id) }
        if rt?.unreviewed == true { rt?.unreviewed = false }
        activity.markReviewed(id)
    }

    // MARK: Who needs you

    /// Sessions needing you outside the current Workspace (shown on the switcher).
    var needsYouElsewhere: Int {
        let here = Set(workspaces.sidebar.sections.flatMap { $0.sessions.map(\.sessionID) })
        return needsYou.subtracting(here).count
    }

    /// Workspaces holding a Session that needs you.
    var workspacesNeedingYou: Set<Int64> {
        Set(needsYou.compactMap { try? store.assignment(of: $0)?.workspaceId })
    }

    /// The next Session that needs you after the selected one, in sidebar order, wrapping around.
    var nextNeedingYou: SessionID? {
        let order = workspaces.sidebar.sections.flatMap { ordered($0.sessions) }.map(\.sessionID)
        let needing = needsYou
        guard !needing.isEmpty else { return nil }
        let ordered = order.filter(needing.contains) + needing.filter { !order.contains($0) }.sorted { $0.rawValue < $1.rawValue }
        let start = signals.selected().flatMap { ordered.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        return ordered[start % ordered.count]
    }

    // MARK: Stable ordering

    func ordered(_ sessions: [SessionSummary]) -> [SessionSummary] {
        _ = sortGeneration
        // First sight: the Sessions not seen yet go above every one seen so far, among themselves in the query
        // order (newest activity first). At launch that is the whole list, so the newest is on top.
        let unseen = sessions.filter { frozenOrder[$0.id] == nil }
        let base = frozenOrder.isEmpty ? 0 : topOrder - unseen.count
        for (i, s) in unseen.enumerated() { frozenOrder[s.id] = base + i }
        if !unseen.isEmpty { topOrder = min(topOrder, base) }
        return sorted(sessions, by: states)
    }

    /// By Attention group, then by frozen position.
    private func sorted(_ sessions: [SessionSummary], by states: [SessionID: AttentionState]) -> [SessionSummary] {
        let keys = sessions.enumerated().map { i, s in
            let group = switch states[s.sessionID] ?? .idle { case .needsYou: 0; case .working: 1; case .doneUnreviewed: 2; case .idle: 3 }
            return (group, frozenOrder[s.id] ?? .min, i)
        }
        return keys.sorted { $0 < $1 }.map { sessions[$0.2] }
    }

    private func grouped(_ sessions: [SessionSummary]) -> [SessionFamily] { ForkFamilies.group(sessions, parents: nested.parents) }

    /// The Session families of a sidebar Section: forks and nested Sessions under the one they came from.
    func families(_ sessions: [SessionSummary]) -> [SessionFamily] { grouped(ordered(sessions)) }

    /// "Sort by recent activity": re-freeze positions from the index order.
    func resort() {
        frozenOrder = [:]
        topOrder = 0
        var i = 0
        for s in workspaces.sidebar.sections.flatMap(\.sessions) { frozenOrder[s.id] = i; i += 1 }
        sortGeneration += 1
    }

    // MARK: Badge, sounds and notifications

    /// Runs `update` now and whenever a signal it reads changes. Whoever starts it also calls `update` when the app becomes active or not.
    func start() {
        withObservationTracking { update() } onChange: { [weak self] in
            Task { @MainActor in self?.start() }
        }
    }

    func update() {
        let candidates = candidates, current = currentStates(candidates)
        show(current)
        let needing = candidates.filter { current[$0] == .needsYou }
        let badge = needing.isEmpty ? nil : "\(needing.count)"
        if let tile = NSApp?.dockTile, tile.badgeLabel != badge { tile.badgeLabel = badge }
        let fresh = needing.subtracting(needsYou)
        if needing != needsYou { needsYou = needing }
        // Notify only when the user isn't already looking at that Session.
        for id in fresh where !(signals.appIsActive() && id == signals.selected()) { notify(id) }
        // Sounds only for Sessions this app runs (ADR 0067): one running in another terminal finishes there,
        // where the user is watching it.
        let ours = Set(signals.runtimes().keys).union(signals.terminals())
        let done = Set(candidates.filter { ours.contains($0) && current[$0] == .doneUnreviewed })
        let looking = signals.appIsActive() ? signals.selected() : nil
        if let sound = soundTracker.update(needing: needing.intersection(ours), done: done, looking: looking),
           Bundle.main.bundleIdentifier != nil {  // unit tests run without an app bundle
            soundPlayer.play(sound)
        }
        // A turn that ends while you look at its Session is reviewed: it mustn't turn "done" once you look away.
        if let looking { markReviewed(looking) }
    }

    private func notify(_ id: SessionID) {
        guard Bundle.main.bundleIdentifier != nil else { return }  // unit tests run without an app bundle
        let center = UNUserNotificationCenter.current()
        let title = workspaces.sidebar.names[id.rawValue] ?? (try? store.session(id))?.flatMap { $0.title ?? $0.firstPrompt } ?? "A Session"
        center.requestAuthorization(options: [.alert, .badge]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Needs you"
            content.body = String(title.prefix(120))
            content.threadIdentifier = id.rawValue
            center.add(UNNotificationRequest(identifier: "needs-you-\(id.rawValue)", content: content, trigger: nil))
        }
    }
}
