import AppCore
import Foundation
import Processes
import Runners
import Synchronization

// Copy of RunnersTests' in-memory connection (test targets can't share code without another target).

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

