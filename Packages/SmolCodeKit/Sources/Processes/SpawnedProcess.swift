import Darwin
import Foundation
import Synchronization

/// A process started by a `ProcessSpawning`. Its exit is observed by a dedicated thread blocked in
/// `waitpid(pid)`, which also reaps it.
public final class SpawnedProcess: Sendable {
    public let entry: LedgerEntry
    public let io: ProcessIO

    private struct State {
        var status: ExitStatus?
        var waiters: [CheckedContinuation<ExitStatus, Never>] = []
    }
    private let state = Mutex(State())

    init(entry: LedgerEntry, io: ProcessIO) {
        self.entry = entry
        self.io = io
    }

    public var pid: Int32 { entry.pid }
    public var pgid: Int32 { entry.pgid }

    /// The exit status once the process has been reaped, otherwise nil.
    public var exitStatus: ExitStatus? { state.withLock { $0.status } }

    public func waitForExit() async -> ExitStatus {
        await withCheckedContinuation { continuation in
            let done = state.withLock { state -> ExitStatus? in
                if let status = state.status { return status }
                state.waiters.append(continuation)
                return nil
            }
            if let done { continuation.resume(returning: done) }
        }
    }

    /// Starts the thread that waits for (and reaps) the process.
    func observeExit() {
        let thread = Thread { [self] in
            var status: Int32 = 0
            var result: pid_t
            repeat { result = waitpid(entry.pid, &status, 0) } while result == -1 && errno == EINTR
            // -1 (ECHILD) means someone else reaped it; we can't know how it ended.
            finish(result == entry.pid ? ExitStatus(waitStatus: status) : .exited(code: -1))
        }
        thread.name = "Processes.waitpid.\(entry.pid)"
        thread.stackSize = 64 * 1024
        thread.start()
    }

    private func finish(_ status: ExitStatus) {
        let waiters = state.withLock { state in
            state.status = status
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume(returning: status) }
    }
}
