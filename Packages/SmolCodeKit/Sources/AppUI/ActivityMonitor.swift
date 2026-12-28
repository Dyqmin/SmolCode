import AppCore
import Foundation
import Runners
import SessionIndex

/// Which Sessions are working right now, from what the agents themselves write: Claude Code's live-session registry
/// (`~/.claude/sessions/<pid>.json`, `status: busy`) and recent JSONL appends, or what a harness's driver reports (ADR 0231).
/// Covers Sessions started in a plain terminal too. Read-only; spawns nothing. Driven by events only: nothing runs while nothing changes.
@MainActor @Observable
final class ActivityMonitor {
    /// Live `claude` processes by Session.
    private(set) var live: [SessionID: LiveSession] = [:]
    /// Sessions whose transcript grew in the last `recentWrite` seconds. It changes only when one starts or stops
    /// writing, so a stream of appends re-renders nothing.
    private(set) var writing: Set<SessionID> = []
    /// The working Sessions of each harness whose driver can tell. Its transcripts' writes don't count then.
    private(set) var reported: [Harness: Set<SessionID>] = [:]
    /// Sessions seen working that have since stopped, not yet looked at (Attention: done, not reviewed).
    private(set) var finished: Set<SessionID> = []

    static let recentWrite: TimeInterval = 10
    /// How long after this app's own process ends its writes still count as its own: the CLI appends
    /// `last-prompt`, `session-owner` and `cost-state` lines while exiting (cli-facts.md), and the file event can
    /// arrive after the exit.
    static let ownExitGrace: TimeInterval = 8

    /// Sessions whose process this app runs, or ran until `ownExitGrace` ago (set by AppModel). Their state comes
    /// from the process itself, which says exactly when a turn runs; their transcript writes aren't activity
    /// elsewhere.
    @ObservationIgnored var ownProcesses: () -> Set<SessionID> = { [] }

    /// The Session whose transcript a file is, nil for any other file and where writes don't mean work (set by AppModel).
    @ObservationIgnored var sessionID: (URL) -> SessionID? = { url in
        url.pathExtension == "jsonl" ? SessionID(url.deletingPathExtension().lastPathComponent) : nil
    }

    /// Last time each Session's transcript grew.
    @ObservationIgnored private var lastWrite: [SessionID: Date] = [:]
    /// Fires when the earliest write in `writing` stops counting.
    @ObservationIgnored private var expiry: Timer?
    @ObservationIgnored private var wasWorking: Set<SessionID> = []
    @ObservationIgnored private var registry: LiveSessionRegistry
    @ObservationIgnored private var watcher: ProjectsWatcher?
    /// An exit source per live pid: a process that dies without removing its file (a crash) is dropped at once.
    @ObservationIgnored private var exits: [Int32: any DispatchSourceProcess] = [:]

    @ObservationIgnored private var lastRead = 0
    /// Reads the live sessions, off the main thread. Tests hold it back.
    @ObservationIgnored private let read: @Sendable (LiveSessionRegistry) async -> [LiveSession]

    init(registry: LiveSessionRegistry = LiveSessionRegistry(), read: @escaping @Sendable (LiveSessionRegistry) async -> [LiveSession] = { registry in
        await Task.detached(priority: .utility) { registry.liveEntries() }.value
    }) {
        self.registry = registry
        self.read = read
    }

    func start() {
        refreshRegistry()
        watchRegistry()
    }

    /// The Accounts changed: read their live-session folders (ADR 0109).
    func setRegistryFolders(_ folders: [URL]) {
        guard folders != registry.directories else { return }
        registry.directories = folders
        if watcher != nil { watchRegistry() }
        refreshRegistry()
    }

    private func watchRegistry() {
        watcher?.stop()
        watcher = ProjectsWatcher(roots: registry.directories, latency: 0.2) { [weak self] _ in
            Task { @MainActor in self?.refreshRegistry() }
        }
        watcher?.start()
    }

    func refreshRegistry() {
        let registry = registry
        lastRead += 1
        let number = lastRead
        Task { [read] in
            let entries = await read(registry)
            guard number == lastRead else { return }  // a newer one says it better
            let map = Dictionary(entries.map { ($0.sessionID, $0) }, uniquingKeysWith: { a, _ in a })
            if map != live { live = map }
            watchExits()
            noteTransitions()
        }
    }

    private func watchExits() {
        let pids = Set(live.values.map(\.pid))
        for (pid, source) in exits where !pids.contains(pid) {
            source.cancel()
            exits[pid] = nil
        }
        for pid in pids where exits[pid] == nil {
            // An already dead pid reports its exit at once.
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.refreshRegistry() } }
            source.resume()
            exits[pid] = source
        }
    }

    /// Called with transcript paths from the projects watcher.
    func transcriptsChanged(_ urls: [URL], now: Date = Date()) {
        let own = noteOwnProcesses()
        var started = false
        // Session transcripts only: a subagent's (`<id>/subagents/agent-*.jsonl`) isn't a Session.
        for url in urls where url.deletingLastPathComponent().lastPathComponent != "subagents" {
            guard let id = sessionID(url) else { continue }
            if own.contains(id) { continue }
            lastWrite[id] = now
            // Checked first: any mutation of an observed property re-renders its readers, even a no-op insert.
            if !writing.contains(id) {
                writing.insert(id)
                started = true
            }
        }
        // A pending expiry moves itself to the latest write when it fires.
        if started || expiry == nil { expire(now: now) }
    }

    /// A harness's working Sessions changed, wherever they run.
    func setReported(_ ids: Set<SessionID>, of harness: Harness) {
        guard reported[harness, default: []] != ids else { return }
        reported[harness] = ids
        noteTransitions()
    }

    /// Drops the writes that stopped counting, notes who stopped working, and waits for the next write to end.
    private func expire(now: Date = Date()) {
        expiry?.invalidate()
        expiry = nil
        let current = writing.filter { lastWrite[$0].map { now.timeIntervalSince($0) < Self.recentWrite } ?? false }
        if current != writing { writing = current }
        noteTransitions(now: now)
        guard let next = current.compactMap({ lastWrite[$0] }).min() else { return }
        expiry = Timer.scheduledTimer(withTimeInterval: next.timeIntervalSince(now) + Self.recentWrite, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.expire() }
        }
        expiry?.tolerance = 0.5
    }

    /// Anything recorded before the app took a Session over is stale: its process speaks for it now.
    @discardableResult
    private func noteOwnProcesses() -> Set<SessionID> {
        let own = ownProcesses()
        for id in own {
            lastWrite[id] = nil
            if writing.contains(id) { writing.remove(id) }
            if finished.contains(id) { finished.remove(id) }
        }
        return own
    }

    /// Working: a live process reports `busy`, its harness's driver says so, or the transcript grew in the last few seconds (covers CLIs
    /// that don't register, and the moments around a status change).
    func isWorking(_ id: SessionID, now: Date = Date()) -> Bool {
        if live[id]?.status == "busy" { return true }
        if reported.values.contains(where: { $0.contains(id) }) { return !ownProcesses().contains(id) }
        guard writing.contains(id), let written = lastWrite[id] else { return false }
        return now.timeIntervalSince(written) < Self.recentWrite
    }

    func isRunning(_ id: SessionID) -> Bool { live[id] != nil }

    /// Records transitions out of "working" (on each write, expiry, report and registry change).
    func noteTransitions(now: Date = Date()) {
        let own = noteOwnProcesses()
        let working = Set(live.keys.filter { isWorking($0, now: now) } + writing.filter { isWorking($0, now: now) })
            .union(reported.values.joined()).subtracting(own)
        let stopped = wasWorking.subtracting(working)
        if !stopped.isSubset(of: finished) { finished.formUnion(stopped) }
        wasWorking = working
    }

    func markReviewed(_ id: SessionID) { if finished.contains(id) { finished.remove(id) } }
}
