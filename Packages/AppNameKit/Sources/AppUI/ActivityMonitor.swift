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
    /// Bumped every few seconds so time-based state ("wrote in the last 10 s") decays without new events.
    private(set) var tick = 0

    static let recentWrite: TimeInterval = 10

    @ObservationIgnored private let registry: LiveSessionRegistry
    @ObservationIgnored private var watcher: ProjectsWatcher?
    @ObservationIgnored private var timer: Timer?

    init(registry: LiveSessionRegistry = LiveSessionRegistry()) {
        self.registry = registry
    }

    func start() {
        refreshRegistry()
        watcher = ProjectsWatcher(root: registry.directory, latency: 0.2) { [weak self] _ in
            Task { @MainActor in self?.refreshRegistry() }
        }
        watcher?.start()
        // Stale registry files stay behind after a crash; a slow re-check catches dead pids.
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick += 1
                self?.refreshRegistry()
                self?.noteTransitions()
            }
        }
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
    func transcriptsChanged(_ urls: [URL]) {
        let now = Date()
        for url in urls where url.pathExtension == "jsonl" {
            lastWrite[SessionID(url.deletingPathExtension().lastPathComponent)] = now
        }
    }

    /// Working: a live process reports `busy`, or the transcript grew in the last few seconds (covers CLIs
    /// that don't register, and the moments around a status change).
    func isWorking(_ id: SessionID, now: Date = Date()) -> Bool {
        _ = tick
        if live[id]?.status == "busy" { return true }
        guard let written = lastWrite[id] else { return false }
        return now.timeIntervalSince(written) < Self.recentWrite
    }

    func isRunning(_ id: SessionID) -> Bool { live[id] != nil }

    /// Sessions seen working that have since stopped, not yet looked at (Attention: done, not reviewed).
    private(set) var finished: Set<SessionID> = []
    @ObservationIgnored private var wasWorking: Set<SessionID> = []

    /// Records transitions out of "working" (call on each tick/refresh).
    func noteTransitions(now: Date = Date()) {
        let working = Set(live.keys.filter { isWorking($0, now: now) } + lastWrite.keys.filter { isWorking($0, now: now) })
        let stopped = wasWorking.subtracting(working)
        if !stopped.isEmpty { finished.formUnion(stopped) }
        wasWorking = working
    }

    func markReviewed(_ id: SessionID) { if finished.contains(id) { finished.remove(id) } }
}
