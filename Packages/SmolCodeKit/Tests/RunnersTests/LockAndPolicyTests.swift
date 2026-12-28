import AppCore
import Darwin
import Foundation
import Processes
import Synchronization
import TestFixtures
import Testing
@testable import Runners

// MARK: - Session lock

@Test func secondAcquirerIsViewOnlyUntilReleased() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let id = SessionID(UUID().uuidString.lowercased())
    let a = try makeLock(dir), b = try makeLock(dir)
    guard case .acquired(let lease) = try a.acquire(id) else { Issue.record("first acquire failed"); return }
    guard case .viewOnly(.lockedByAnotherInstance) = try b.acquire(id) else { Issue.record("second got it"); return }
    // A different Session is independent.
    guard case .acquired(let other) = try b.acquire(SessionID(UUID().uuidString)) else { Issue.record(); return }
    other.release()
    lease.release()
    guard case .acquired(let again) = try b.acquire(id) else { Issue.record("not released"); return }
    again.release()
}

@Test func lockRejectsPathLikeSessionIDs() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(throws: SessionLockError.self) { try makeLock(dir).acquire(SessionID("../x")) }
}

@Test func staleRegistryEntriesDontBlock() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    // Fixture registry: pid 4242 with a 2026-11-20 start time, pid 99999 without one. Neither is a live
    // process with that start time here.
    let registry = LiveSessionRegistry(directory: Fixtures.claudeHome.appending(path: "sessions"))
    #expect(Set(registry.entries().map(\.pid)) == [4242, 99999])
    let lock = FileSessionLock(locksDirectory: dir.appending(path: "locks"), registry: registry)
    for entry in registry.entries() {
        if entry.pid == 99999 { #expect(ProcessTable.info(pid: 99999) == nil) } // the fixture assumes this
        guard case .acquired(let lease) = try lock.acquire(entry.sessionID) else {
            Issue.record("stale entry \(entry.pid) blocked"); continue
        }
        lease.release()
    }
}

@Test func liveRegistryEntryMakesTheSessionViewOnly() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let sessions = dir.appending(path: "sessions")
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    let me = getpid()
    let start = try #require(ProcessTable.info(pid: me)).startTime
    let live = SessionID(UUID().uuidString.lowercased())
    let reused = SessionID(UUID().uuidString.lowercased())
    func write(_ name: String, _ session: SessionID, procStart: Date) throws {
        let entry: JSONValue = ["pid": .number(Double(me)), "sessionId": .string(session.rawValue),
                                "procStart": .string(LiveSessionRegistry.formatProcStart(procStart)),
                                "kind": "interactive", "entrypoint": "cli", "status": "busy", "name": "t"]
        try Data(try encode(entry).utf8).write(to: sessions.appending(path: name))
    }
    try write("\(me).json", live, procStart: start)
    // Same pid, other start time: a reused pid, so the file is stale.
    try write("1.json", reused, procStart: start.addingTimeInterval(-3600))
    // Key files hold secrets and must never be read; an unreadable one proves it isn't opened.
    let key = sessions.appending(path: "\(me).abc.key")
    try Data("secret".utf8).write(to: key)
    chmod(key.path, 0)

    let lock = FileSessionLock(locksDirectory: dir.appending(path: "locks"),
                               registry: LiveSessionRegistry(directory: sessions))
    guard case .viewOnly(.runningElsewhere(let owner)) = try lock.acquire(live) else {
        Issue.record("live entry not detected"); return
    }
    #expect(owner.pid == me && owner.entrypoint == "cli" && owner.status == "busy")
    guard case .acquired(let lease) = try lock.acquire(reused) else { Issue.record("reused pid blocked"); return }
    lease.release()
    // View-only must not leave the flock held.
    let noRegistry = FileSessionLock(locksDirectory: dir.appending(path: "locks"),
                                     registry: LiveSessionRegistry(directory: dir.appending(path: "none")))
    guard case .acquired(let l2) = try noRegistry.acquire(live) else { Issue.record("flock leaked"); return }
    l2.release()
}

/// A terminal Strategy's `forkpty` child holds a copy of every descriptor until it execs: the lock must not be
/// one of them, or a lock just released looks held (`liveRegistryEntryMakesTheSessionViewOnly` failed now and
/// then when the whole suite ran). Without close-on-fork ~2% of these rounds fail.
@Test func releasedLockIsFreeWhileATerminalProcessSpawns() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let lock = try makeLock(dir)
    let stop = Atomic(false)
    let spawning = Thread {
        let path = strdup("/usr/bin/true")
        defer { free(path) }
        var argv: [UnsafeMutablePointer<CChar>?] = [path, nil]
        while !stop.load(ordering: .relaxed) {
            var master: Int32 = -1
            let pid = forkpty(&master, nil, nil, nil)
            if pid == 0 { execv(path, &argv); _exit(127) }
            guard pid > 0 else { continue }
            var status: Int32 = 0
            waitpid(pid, &status, 0)
            close(master)
        }
    }
    spawning.start()
    defer { stop.store(true, ordering: .relaxed) }
    var held = 0
    for _ in 0..<500 {
        let id = SessionID(UUID().uuidString.lowercased())
        guard case .acquired(let lease) = try lock.acquire(id) else { held += 1; continue }
        lease.release()
        guard case .acquired(let again) = try lock.acquire(id) else { held += 1; continue }
        again.release()
    }
    #expect(held == 0)
}

@Test func procStartIsUTC() throws {
    let date = try #require(LiveSessionRegistry.parseProcStart("Thu Nov 26 23:28:10 2026"))
    #expect(date == Date(timeIntervalSince1970: 1_795_735_690))
    #expect(LiveSessionRegistry.parseProcStart("Fri Nov  6 09:00:00 2026") != nil)
    #expect(LiveSessionRegistry.parseProcStart("garbage") == nil)
}

// MARK: - Policy

@Test func idleTimeoutStopsOnlyIdleRunners() {
    let t0 = ContinuousClock.now
    let policy = RunnerPolicy()
    let runners = [
        RunnerPolicy.Snapshot(session: SessionID("idle-old"), state: .idle, lastActivity: t0),
        RunnerPolicy.Snapshot(session: SessionID("idle-new"), state: .idle, lastActivity: t0 + .seconds(200)),
        RunnerPolicy.Snapshot(session: SessionID("running"), state: .running, lastActivity: t0),
        RunnerPolicy.Snapshot(session: SessionID("approval"), state: .awaitingApproval, lastActivity: t0),
        RunnerPolicy.Snapshot(session: SessionID("exited"), state: .exited(status: 0), lastActivity: t0),
    ]
    #expect(policy.idleTimedOut(runners, now: t0 + .seconds(299)).isEmpty)
    #expect(policy.idleTimedOut(runners, now: t0 + .seconds(300)) == [SessionID("idle-old")])
    #expect(policy.idleTimedOut(runners, now: t0 + .seconds(500)) == [SessionID("idle-old"), SessionID("idle-new")])
}

@Test func concurrencyLimitEvictsTheLeastRecentlyUsedIdleRunner() {
    let t0 = ContinuousClock.now
    let policy = RunnerPolicy(maxRunning: 4)
    func snap(_ s: String, _ state: RunnerState, _ t: Int) -> RunnerPolicy.Snapshot {
        RunnerPolicy.Snapshot(session: SessionID(s), state: state, lastActivity: t0 + .seconds(t))
    }
    let three = [snap("a", .idle, 5), snap("b", .running, 1), snap("c", .idle, 2)]
    #expect(policy.admit(SessionID("new"), among: three) == .admit)
    let four = three + [snap("d", .awaitingApproval, 0), snap("gone", .exited(status: 0), 0)]
    #expect(policy.admit(SessionID("new"), among: four) == .evict([SessionID("c")]))
    // Restarting a Session already counted doesn't evict anything.
    #expect(policy.admit(SessionID("a"), among: four) == .admit)
    let busy = [snap("a", .running, 0), snap("b", .running, 1), snap("c", .awaitingApproval, 2), snap("d", .running, 3)]
    #expect(policy.admit(SessionID("new"), among: busy)
            == .atCapacity(busy: ["a", "b", "c", "d"].map(SessionID.init)))
    // A lowered limit: stops idle ones oldest first, but never busy ones; if that can't make room, ask.
    #expect(RunnerPolicy(maxRunning: 3).admit(SessionID("new"), among: four) == .evict([SessionID("c"), SessionID("a")]))
    #expect(RunnerPolicy(maxRunning: 2).admit(SessionID("new"), among: four)
            == .atCapacity(busy: [SessionID("b"), SessionID("d")]))
}

@MainActor
@Test func poolAppliesThePolicyWithAnInjectedClock() async throws {
    let clock = TestClock()
    let pool = RunnerPool(policy: RunnerPolicy(idleTimeout: .seconds(300), maxRunning: 2), now: { clock.now })
    let cwd = URL(fileURLWithPath: "/tmp")
    let a = FakeRunner(clock: clock), b = FakeRunner(clock: clock), c = FakeRunner(clock: clock)
    try await pool.start(a, .resume(SessionID("a")), cwd: cwd)
    clock.advance(.seconds(10))
    try await pool.start(b, .resume(SessionID("b")), cwd: cwd)
    clock.advance(.seconds(10))

    // At the limit: the LRU idle runner (a) is stopped.
    try await pool.start(c, .resume(SessionID("c")), cwd: cwd)
    #expect(a.shutdownCount == 1 && b.shutdownCount == 0)

    // Both busy: starting another asks the user instead of stopping one.
    try await b.send("x"); try await c.send("y")
    let d = FakeRunner(clock: clock)
    await #expect(throws: RunnerPoolError.atCapacity(busy: [SessionID("b"), SessionID("c")].sorted { $0.rawValue < $1.rawValue })) {
        do { try await pool.start(d, .resume(SessionID("d")), cwd: cwd) } catch let RunnerPoolError.atCapacity(busy) {
            throw RunnerPoolError.atCapacity(busy: busy.sorted { $0.rawValue < $1.rawValue })
        }
    }
    #expect(d.currentState == .exited(status: nil))

    // Idle timeout: only idle runners past 5 minutes are stopped.
    c.currentState = .idle
    clock.advance(.seconds(299))
    #expect(await pool.sweep().isEmpty)
    clock.advance(.seconds(1))
    #expect(await pool.sweep() == [SessionID("c")])
    #expect(b.shutdownCount == 0 && c.shutdownCount == 1)
}

@MainActor
@Test func shutdownAllStopsRunnersInParallel() async throws {
    let clock = TestClock()
    let pool = RunnerPool(policy: RunnerPolicy(idleTimeout: .seconds(300), maxRunning: 4), now: { clock.now })
    let cwd = URL(fileURLWithPath: "/tmp")
    let runners = (0..<4).map { _ in FakeRunner(clock: clock) }
    for (i, r) in runners.enumerated() {
        r.shutdownDelay = .milliseconds(300)
        try await pool.start(r, .resume(SessionID("s\(i)")), cwd: cwd)
    }
    let started = ContinuousClock.now
    await pool.shutdownAll()
    let elapsed = ContinuousClock.now - started
    #expect(runners.allSatisfy { $0.shutdownCount == 1 })
    // Four 300 ms shutdowns one after another would take 1.2 s; in parallel about 0.3 s.
    #expect(elapsed < .milliseconds(900))
}

@MainActor
@Test func aClosedPoolStartsNothing() async throws {
    let clock = TestClock(), pool = RunnerPool(now: { clock.now }), runner = FakeRunner(clock: clock)
    await pool.shutdownAll()
    await #expect(throws: RunnerPoolError.closing) { try await pool.start(runner, .new(SessionID("s")), cwd: URL(fileURLWithPath: "/tmp")) }
    #expect(runner.sessionID == nil && pool.runner(for: SessionID("s")) == nil)
}

/// Its process appears after the pool began to close: that's not over before it's stopped.
@MainActor
@Test func closingStopsAProcessThatAppearsLate() async throws {
    let clock = TestClock(), pool = RunnerPool(now: { clock.now }), runner = FakeRunner(clock: clock), cwd = URL(fileURLWithPath: "/tmp")
    var held = true, began = false
    let start = Task {
        try await pool.start(runner, .new(SessionID("s")), cwd: cwd) {
            began = true
            for _ in 0..<1000 where held { try await Task.sleep(for: .milliseconds(2)) }  // ends in any case
            try await runner.start(.new(SessionID("s")), cwd: cwd)
        }
    }
    #expect(await eventually { began })
    let closing = Task { await pool.shutdownAll() }
    for _ in 0..<50 { await Task.yield() }
    held = false
    await closing.value
    await #expect(throws: RunnerPoolError.closing) { try await start.value }
    #expect(runner.sessionID != nil && runner.currentState == .exited(status: 0))
}

/// A process that never appears: the app stops waiting (`AppLifecycleDelegate.limit`), and the pool with it.
@MainActor
@Test func closingDoesntOutlastItsCaller() async throws {
    let clock = TestClock(), pool = RunnerPool(now: { clock.now }), runner = FakeRunner(clock: clock)
    var began = false
    let start = Task {
        try await pool.start(runner, .new(SessionID("s")), cwd: URL(fileURLWithPath: "/tmp")) {
            began = true
            try await Task.sleep(for: .seconds(20))
        }
    }
    #expect(await eventually { began })
    let closing = Task { await pool.shutdownAll() }
    try await Task.sleep(for: .milliseconds(50))
    let started = ContinuousClock.now
    closing.cancel()
    await closing.value
    #expect(ContinuousClock.now - started < .seconds(2))
    start.cancel()
    _ = await start.result
}

/// Stopping one takes seconds: another that got a prompt meanwhile isn't idle any more.
@Test @MainActor func aSweepLeavesARunnerThatGotBusyMeanwhile() async throws {
    let clock = TestClock(), cwd = URL(fileURLWithPath: "/tmp")
    let pool = RunnerPool(policy: RunnerPolicy(idleTimeout: .seconds(300)), now: { clock.now })
    let runners = ["a", "b"].map { _ in FakeRunner(clock: clock) }
    for (runner, id) in zip(runners, ["a", "b"]) {
        runner.shutdownDelay = .milliseconds(100)
        try await pool.start(runner, .resume(SessionID(id)), cwd: cwd)
    }
    clock.advance(.seconds(300))
    let sweep = Task { await pool.sweep() }
    #expect(await eventually { runners.contains(where: \.isStopping) })
    let other = try #require(runners.first { !$0.isStopping })
    try await other.send("x")
    #expect(await sweep.value.count == 1)
    #expect(other.shutdownCount == 0 && other.currentState == .running)
}

/// The same when it makes room: with a lower limit it stops several.
@Test @MainActor func makingRoomLeavesARunnerThatGotBusyMeanwhile() async throws {
    let clock = TestClock(), cwd = URL(fileURLWithPath: "/tmp")
    let pool = RunnerPool(policy: RunnerPolicy(maxRunning: 3), now: { clock.now })
    let runners = (0..<3).map { _ in FakeRunner(clock: clock) }
    for (i, runner) in runners.enumerated() {
        runner.shutdownDelay = .milliseconds(100)
        try await pool.start(runner, .resume(SessionID("s\(i)")), cwd: cwd)
        clock.advance(.seconds(1))
    }
    pool.policy = RunnerPolicy(maxRunning: 2)
    let new = FakeRunner(clock: clock)
    let start = Task { try await pool.start(new, .resume(SessionID("new")), cwd: cwd) }
    #expect(await eventually { runners[0].isStopping })
    try await runners[1].send("x")
    try await start.value
    #expect(runners[1].shutdownCount == 0 && runners.map(\.shutdownCount) == [1, 0, 1])
}

/// Its commands would end with the process (ADR 0225).
@Test @MainActor func aRunnerWithRunningCommandsIsKeptAlive() async throws {
    let clock = TestClock()
    let pool = RunnerPool(policy: RunnerPolicy(idleTimeout: .seconds(300), maxRunning: 1), now: { clock.now })
    let a = FakeRunner(clock: clock), b = FakeRunner(clock: clock), cwd = URL(fileURLWithPath: "/tmp")
    try await pool.start(a, .resume(SessionID("a")), cwd: cwd)
    a.hasRunningCommands = true
    clock.advance(.seconds(3600))
    #expect(await pool.sweep().isEmpty)
    await #expect(throws: RunnerPoolError.atCapacity(busy: [SessionID("a")])) { try await pool.start(b, .resume(SessionID("b")), cwd: cwd) }
    a.hasRunningCommands = false
    #expect(await pool.sweep() == [SessionID("a")])
}
