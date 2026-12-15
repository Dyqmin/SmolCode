import AppCore
import Foundation
import Runners
import SessionIndex

/// Which Sessions are working right now, from what Claude Code itself writes: the live-session registry
/// (`~/.claude/sessions/<pid>.json`, `status: busy`) and recent JSONL appends. Covers Sessions started in a
/// plain terminal too. Read-only; spawns nothing.
@MainActor @Observable
final class ActivityMonitor {
    /// Live `claude` processes by Session.
    private(set) var live: [SessionID: LiveSession] = [:]
    /// Last time each Session's transcript grew.
    private(set) var lastWrite: [SessionID: Date] = [:]
    /// Bumped every few seconds while time-based state ("wrote in the last 10 s") is decaying, so it ends without
    /// new events. Left alone otherwise: every view showing an Attention state would re-render on each bump.
    private(set) var tick = 0

    static let recentWrite: TimeInterval = 10
    /// How long after this app's own process was last seen its writes still count as its own: the CLI appends
    /// `last-prompt`, `session-owner` and `cost-state` lines while exiting (cli-facts.md), and the file event
    /// can arrive after the exit. Covers the 3 s tick too.
    static let ownExitGrace: TimeInterval = 8

    /// Sessions whose process this app runs right now (set by AppModel). Their state comes from the process
    /// itself, which says exactly when a turn runs; their transcript writes aren't activity elsewhere.
    @ObservationIgnored var ownProcesses: () -> Set<SessionID> = { [] }
    @ObservationIgnored private var ownSeen: [SessionID: Date] = [:]

    @ObservationIgnored private var registry: LiveSessionRegistry
    @ObservationIgnored private var watcher: ProjectsWatcher?
    @ObservationIgnored private var timer: Timer?

    init(registry: LiveSessionRegistry = LiveSessionRegistry()) {
        self.registry = registry
    }

    func start() {
        refreshRegistry()
        watchRegistry()
        // The folder is re-read when it changes; stale files stay behind after a crash, so a slow check of the
        // known pids (one sysctl each, no file reads) drops processes that died without removing theirs.
        timer = Timer.scheduledTimer(withTimeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.hasDecayingWrites() { self.tick += 1 }
                self.noteOwnProcesses()
                self.dropDeadProcesses()
                self.noteTransitions()
            }
        }
        timer?.tolerance = 1
    }

    static let tickInterval: TimeInterval = 3

    /// A transcript write still counts as "working", or stopped counting since the last tick.
    private func hasDecayingWrites(now: Date = Date()) -> Bool {
        lastWrite.values.contains { now.timeIntervalSince($0) < Self.recentWrite + Self.tickInterval }
    }

    private func dropDeadProcesses() {
        guard !live.isEmpty else { return }
        let alive = live.filter { LiveSessionRegistry.isAlive($0.value) }
        if alive.count != live.count { live = alive }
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

    func stop() {
        watcher?.stop()
        timer?.invalidate()
    }

    func refreshRegistry() {
        let registry = registry
        Task {
            let entries = await Task.detached(priority: .utility) { registry.liveEntries() }.value
            let map = Dictionary(entries.map { ($0.sessionID, $0) }, uniquingKeysWith: { a, _ in a })
            if map != live { live = map }
        }
    }

    /// Called with transcript paths from the projects watcher.
    func transcriptsChanged(_ urls: [URL], now: Date = Date()) {
        noteOwnProcesses(now: now)
        for url in urls where url.pathExtension == "jsonl" {
            let id = SessionID(url.deletingPathExtension().lastPathComponent)
            if isOwn(id, now: now) { continue }
            lastWrite[id] = now
        }
    }

    /// Remembers when each of this app's own processes was last seen, so writes made while it exits stay its own.
    private func noteOwnProcesses(now: Date = Date()) {
        for id in ownProcesses() {
            ownSeen[id] = now
            // Anything recorded before the app took the Session over is stale now.
            if lastWrite[id] != nil { lastWrite[id] = nil }
            if finished.contains(id) { finished.remove(id) }
        }
    }

    /// The app runs this Session's process, or did a moment ago.
    private func isOwn(_ id: SessionID, now: Date) -> Bool {
        guard let seen = ownSeen[id] else { return false }
        return now.timeIntervalSince(seen) < Self.ownExitGrace
    }

    /// Working: a live process reports `busy`, or the transcript grew in the last few seconds (covers CLIs
    /// that don't register, and the moments around a status change).
    func isWorking(_ id: SessionID, now: Date = Date()) -> Bool {
        if live[id]?.status == "busy" { return true }
        guard let written = lastWrite[id] else { return false }
        _ = tick // only what depends on the clock re-renders on a tick
        return now.timeIntervalSince(written) < Self.recentWrite
    }

    func isRunning(_ id: SessionID) -> Bool { live[id] != nil }

    /// Sessions seen working that have since stopped, not yet looked at (Attention: done, not reviewed).
    private(set) var finished: Set<SessionID> = []
    @ObservationIgnored private var wasWorking: Set<SessionID> = []

    /// Records transitions out of "working" (call on each tick/refresh).
    func noteTransitions(now: Date = Date()) {
        noteOwnProcesses(now: now)
        let working = Set((live.keys.filter { isWorking($0, now: now) } + lastWrite.keys.filter { isWorking($0, now: now) })
            .filter { !isOwn($0, now: now) })
        let stopped = wasWorking.subtracting(working)
        if !stopped.isEmpty { finished.formUnion(stopped) }
        wasWorking = working
    }

    func markReviewed(_ id: SessionID) { if finished.contains(id) { finished.remove(id) } }
}
