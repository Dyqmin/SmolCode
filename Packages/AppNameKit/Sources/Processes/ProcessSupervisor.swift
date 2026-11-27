import AppCore
import Darwin
import Foundation
import os

/// Owns every process the app starts (ADR 0010): spawn + Ledger, shutdown, audit and the reaper.
///
/// - `start` spawns and records the Ledger entry before returning.
/// - When a Session's process exits (on its own or via `stop`), whatever is left in its process group is
///   shut down, the Ledger entry is removed, and marked processes of that Session that escaped the group are
///   killed.
/// - `reapOnLaunch` then `audit` on app start, before anything else spawns.
public actor ProcessSupervisor {
    public typealias Log = @Sendable (String) -> Void

    private let ledger: any ProcessLedger
    private let spawner: any ProcessSpawning
    private let gracePeriod: Duration
    private let log: Log

    private var running: [SessionID: SpawnedProcess] = [:]
    /// Sessions being spawned: not yet in `running` or the Ledger, but not leaks.
    private var starting: Set<SessionID> = []

    public init(ledger: any ProcessLedger, spawner: any ProcessSpawning = PosixSpawner(),
                gracePeriod: Duration = .seconds(2), log: Log? = nil) {
        self.ledger = ledger
        self.spawner = spawner
        self.gracePeriod = gracePeriod
        self.log = log ?? { message in
            Logger(subsystem: AppIdentity.name, category: "Processes").notice("\(message, privacy: .public)")
        }
    }

    public var runningSessions: [SessionID: LedgerEntry] { running.mapValues(\.entry) }

    // MARK: - Spawn

    public struct AlreadyRunning: Error, Sendable { public var session: SessionID }

    /// Spawns the request in its own process group and records it in the Ledger.
    public func start(_ request: SpawnRequest) async throws -> SpawnedProcess {
        let session = request.session
        guard running[session] == nil, !starting.contains(session) else { throw AlreadyRunning(session: session) }
        starting.insert(session)
        defer { starting.remove(session) }

        let process = try spawner.spawn(request)
        do {
            try await ledger.record(process.entry)
        } catch {
            log("Ledger write failed for \(session); stopping pid \(process.pid): \(error)")
            await terminateGroup(process)
            _ = await process.waitForExit()
            throw error
        }
        running[session] = process
        log("Spawned \(session): pid \(process.pid)")
        Task { [weak self] in
            _ = await process.waitForExit()
            await self?.processExited(process)
        }
        return process
    }

    // MARK: - Shutdown

    /// SIGTERM to the group, wait `gracePeriod`, SIGKILL if anything is left; then confirm and clean up.
    /// Returns nil if the Session isn't running.
    @discardableResult
    public func stop(_ session: SessionID) async -> ExitStatus? {
        guard let process = running[session] else { return nil }
        await terminateGroup(process)
        let status = await process.waitForExit()
        await cleanUp(after: process)
        return status
    }

    public func stopAll() async {
        for session in running.keys { await stop(session) }
    }

    private func processExited(_ process: SpawnedProcess) async {
        guard running[process.entry.session] === process else { return }
        // The leader is gone; children left in its group have outlived their purpose.
        if groupExists(process.pgid) { await terminateGroup(process) }
        await cleanUp(after: process)
    }

    /// Confirmed exit: remove the Ledger entry, then kill marked processes of this Session that left the
    /// group (the audit after each shutdown, scoped to this Session).
    private func cleanUp(after process: SpawnedProcess) async {
        let session = process.entry.session
        guard running[session] === process else { return }
        running[session] = nil
        do { try await ledger.remove(process.entry) } catch {
            log("Ledger remove failed for \(session): \(error)")
        }
        log("Exited \(session): pid \(process.pid), \(process.exitStatus.map { "\($0)" } ?? "unknown")")
        let escaped = ProcessTable.markedProcesses().filter { $0.session == session }
        if running[session] == nil, !starting.contains(session), !escaped.isEmpty {
            log("Leak after shutdown of \(session): pids \(escaped.map(\.pid))")
            await kill(escaped)
        }
    }

    private func terminateGroup(_ process: SpawnedProcess) async {
        let pgid = process.pgid
        guard pgid > 1, pgid != getpgrp() else { return }
        killpg(pgid, SIGTERM)
        if await waitUntil(timeout: gracePeriod, { !self.groupExists(pgid) }) { return }
        log("Group \(pgid) still alive after SIGTERM; sending SIGKILL")
        killpg(pgid, SIGKILL)
        _ = await waitUntil(timeout: .seconds(2), { !self.groupExists(pgid) })
    }

    private nonisolated func groupExists(_ pgid: Int32) -> Bool {
        killpg(pgid, 0) == 0 || errno == EPERM
    }

    // MARK: - Reaper and audit

    public struct ReapReport: Sendable, Hashable {
        /// Entries whose process was still alive (start time matched) and was killed.
        public var killed: [LedgerEntry]
        /// Entries whose pid was gone or reused (start time didn't match); dropped untouched.
        public var skipped: [LedgerEntry]
    }

    /// On launch, before anything spawns: kills Ledger entries left by a crash, only where the pid's start
    /// time still matches, and drops every entry. Run `audit()` afterwards.
    public func reapOnLaunch() async throws -> ReapReport {
        var report = ReapReport(killed: [], skipped: [])
        for entry in try await ledger.entries() where running[entry.session]?.pid != entry.pid {
            if ProcessTable.isAlive(pid: entry.pid, startTime: entry.startTime) {
                log("Reaping \(entry.session): pid \(entry.pid), group \(entry.pgid)")
                await reap(entry)
                report.killed.append(entry)
            } else {
                report.skipped.append(entry)
            }
            try await ledger.remove(entry)
        }
        return report
    }

    private func reap(_ entry: LedgerEntry) async {
        guard entry.pgid > 1, entry.pgid != getpgrp() else { return }
        // pid == pgid and its start time matched, so the group is the one we started.
        killpg(entry.pgid, SIGTERM)
        if await waitUntil(timeout: gracePeriod, { !self.groupExists(entry.pgid) }) { return }
        killpg(entry.pgid, SIGKILL)
        _ = await waitUntil(timeout: .seconds(2), { !self.groupExists(entry.pgid) })
    }

    /// Finds processes carrying the Marker whose Session is neither in the Ledger nor running here, kills
    /// them and returns them. `scope` limits which Sessions are considered (tests use it; the app passes
    /// nothing, since every Marker value is ours).
    @discardableResult
    public func audit(scope: @Sendable (SessionID) -> Bool = { _ in true }) async throws -> [MarkedProcess] {
        let expected = Set(try await ledger.entries().map(\.session))
            .union(running.keys).union(starting)
        let leaks = ProcessTable.markedProcesses().filter { scope($0.session) && !expected.contains($0.session) }
        guard !leaks.isEmpty else { return [] }
        for leak in leaks { log("Leak: \(leak.session) pid \(leak.pid) group \(leak.pgid)") }
        await kill(leaks)
        return leaks
    }

    /// Kills individual marked processes: SIGTERM, wait, SIGKILL. Each pid is re-checked against its start
    /// time before every signal. Only the marked pids are signalled, never their (possibly unmarked) group.
    private func kill(_ processes: [MarkedProcess]) async {
        @Sendable func alive(_ p: MarkedProcess) -> Bool { ProcessTable.isAlive(pid: p.pid, startTime: p.startTime) }
        for p in processes where alive(p) { Darwin.kill(p.pid, SIGTERM) }
        if await waitUntil(timeout: gracePeriod, { !processes.contains(where: alive) }) { return }
        for p in processes where alive(p) { Darwin.kill(p.pid, SIGKILL) }
        _ = await waitUntil(timeout: .seconds(2), { !processes.contains(where: alive) })
    }

    /// Polls `condition` every 20 ms until it holds (true) or `timeout` passes (false).
    private nonisolated func waitUntil(timeout: Duration, _ condition: @Sendable () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while true {
            if condition() { return true }
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
