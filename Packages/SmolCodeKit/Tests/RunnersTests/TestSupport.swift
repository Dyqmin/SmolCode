import AppCore
import Foundation
import Processes
import Synchronization
import TestFixtures
@testable import Runners

// The real `claude` is never spawned in these tests: streams are replayed through an in-memory connection
// or a fake `claude` shell script.

/// An in-memory headless process: the test feeds stdout lines and reads what the Runner wrote to stdin.
/// Closing stdin makes it exit with status 0, like `claude -p`.
final class InMemoryConnection: HeadlessConnection {
    let stdoutLines: AsyncStream<String>
    private let stdout: AsyncStream<String>.Continuation
    private struct State {
        var written: [String] = []
        var exit: HeadlessExit?
        var waiters: [CheckedContinuation<HeadlessExit, Never>] = []
        var terminated = false
    }
    private let state = Mutex(State())

    init() { (stdoutLines, stdout) = AsyncStream.makeStream(of: String.self) }

    var written: [String] { state.withLock { $0.written } }
    var terminated: Bool { state.withLock { $0.terminated } }

    func emit(_ line: String) { stdout.yield(line) }

    func exit(_ exit: HeadlessExit) {
        stdout.finish()
        let waiters = state.withLock { s -> [CheckedContinuation<HeadlessExit, Never>] in
            guard s.exit == nil else { return [] }
            s.exit = exit
            defer { s.waiters = [] }
            return s.waiters
        }
        for w in waiters { w.resume(returning: exit) }
    }

    func write(_ line: String) async throws {
        try state.withLock { s in
            guard s.exit == nil else { throw POSIXError(.EPIPE) }
            s.written.append(line)
        }
    }

    func closeInput() async { exit(HeadlessExit(status: .exited(code: 0), stderr: "")) }

    func waitForExit() async -> HeadlessExit {
        await withCheckedContinuation { c in
            let done = state.withLock { s -> HeadlessExit? in
                if let e = s.exit { return e }
                s.waiters.append(c)
                return nil
            }
            if let done { c.resume(returning: done) }
        }
    }

    func terminate() async {
        state.withLock { $0.terminated = true }
        exit(HeadlessExit(status: .signaled(signal: 15), stderr: ""))
    }
}

final class InMemoryLauncher: HeadlessLaunching {
    let connection = InMemoryConnection()
    private let commands = Mutex<[HeadlessCommand]>([])
    var launched: [HeadlessCommand] { commands.withLock { $0 } }

    func launch(_ command: HeadlessCommand) async throws -> any HeadlessConnection {
        commands.withLock { $0.append(command) }
        return connection
    }
}

/// A fresh temp folder per test, removed by the caller.
func makeTempDir(_ name: String = "RunnersTests") throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// A lock in a temp folder with an empty sessions registry.
func makeLock(_ dir: URL) throws -> FileSessionLock {
    let registry = dir.appending(path: "sessions")
    try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
    return FileSessionLock(locksDirectory: dir.appending(path: "locks"),
                           registry: LiveSessionRegistry(directory: registry))
}

func fixtureLines(_ name: String) throws -> [String] {
    try String(contentsOf: Fixtures.streams.appending(path: name), encoding: .utf8)
        .split(separator: "\n").map(String.init)
}

func json(_ line: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
}

func encode(_ value: JSONValue) throws -> String {
    String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
}

@MainActor
func eventually(_ timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

/// A settable clock for policy tests.
final class TestClock: Sendable {
    private let current = Mutex(ContinuousClock.now)
    var now: ContinuousClock.Instant { current.withLock { $0 } }
    func advance(_ d: Duration) { current.withLock { $0 = $0 + d } }
}

/// A Runner whose state the test sets directly.
@MainActor
final class FakeRunner: SessionRunner {
    let capabilities: StrategyCapabilities = []
    let state: AsyncStream<RunnerState>
    private let continuation: AsyncStream<RunnerState>.Continuation
    var currentState: RunnerState = .exited(status: nil)
    var lastActivity: ContinuousClock.Instant
    var sessionID: SessionID?
    var shutdownCount = 0
    private(set) var isStopping = false
    var hasRunningCommands = false
    /// How long `shutdown()` takes (a stand-in for the grace period).
    var shutdownDelay: Duration = .zero
    private let clock: TestClock

    init(clock: TestClock) {
        self.clock = clock
        lastActivity = clock.now
        (state, continuation) = AsyncStream.makeStream(of: RunnerState.self)
    }

    func start(_ launch: SessionLaunch, cwd: URL) async throws {
        sessionID = launch.sessionID
        currentState = .idle
        lastActivity = clock.now
    }
    func send(_ prompt: String) async throws { currentState = .running; lastActivity = clock.now }
    func interrupt() async throws {}
    func shutdown() async {
        isStopping = true
        defer { isStopping = false }
        if shutdownDelay > .zero { try? await Task.sleep(for: shutdownDelay) }
        shutdownCount += 1
        currentState = .exited(status: 0)
    }
}
