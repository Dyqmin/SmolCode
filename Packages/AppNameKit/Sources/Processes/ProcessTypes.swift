import AppCore
import Foundation

/// What to spawn. Every spawn gets its own process group, a scrubbed environment and the Marker env var.
public struct SpawnRequest: Sendable {
    public var executable: URL
    public var arguments: [String]
    /// Base environment. Inherited Claude Code variables are stripped and the Marker is added at spawn
    /// (see `SpawnEnvironment`).
    public var environment: [String: String]
    /// Variables the app sets on purpose, added after scrubbing (so `CLAUDE_CODE_*` ones survive).
    public var addedEnvironment: [String: String]
    public var workingDirectory: URL
    public var session: SessionID
    public var io: SpawnIO

    public init(executable: URL, arguments: [String],
                environment: [String: String] = ProcessInfo.processInfo.environment,
                addedEnvironment: [String: String] = [:],
                workingDirectory: URL, session: SessionID, io: SpawnIO = .pipes(stdin: .pipe)) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.addedEnvironment = addedEnvironment
        self.workingDirectory = workingDirectory
        self.session = session
        self.io = io
    }
}

/// How the child's standard streams are connected. `PosixSpawner.spawn` switches on this; everything else
/// (Ledger, shutdown, audit) is shared.
public enum SpawnIO: Sendable, Hashable {
    /// stdout and stderr are pipes; stdin is a pipe or `/dev/null`. Never left unconnected.
    case pipes(stdin: StandardInput)
    /// A pseudo-terminal of this size (`forkpty`, terminal Strategy). stdin, stdout and stderr are the PTY;
    /// the child is a session leader (so its own process group) with the PTY as controlling terminal.
    case pty(columns: UInt16, rows: UInt16)
}

public enum StandardInput: Sendable, Hashable {
    case pipe
    case nullDevice
}

/// The parent's ends of the child's streams.
public enum ProcessIO: Sendable {
    /// `stdin` is nil when the child was given `/dev/null`.
    case pipes(stdin: FileHandle?, stdout: FileHandle, stderr: FileHandle)
    /// The PTY master: read the child's output, write its input, resize it. Closing it sends SIGHUP.
    case pty(master: PseudoTerminal)
}

/// How a process ended (the `waitpid` status).
public enum ExitStatus: Sendable, Hashable {
    case exited(code: Int32)
    case signaled(signal: Int32)

    init(waitStatus status: Int32) {
        let signal = status & 0x7f
        self = signal == 0 ? .exited(code: (status >> 8) & 0xff) : .signaled(signal: signal)
    }
}

/// One Ledger row: recorded on spawn, removed on confirmed exit.
public struct LedgerEntry: Sendable, Codable, Hashable {
    public var session: SessionID
    public var pgid: Int32
    public var pid: Int32
    /// Process start time (`kp_proc.p_starttime`), used to tell a live process from a reused PID.
    public var startTime: Date

    public init(session: SessionID, pgid: Int32, pid: Int32, startTime: Date) {
        self.session = session
        self.pgid = pgid
        self.pid = pid
        self.startTime = startTime
    }
}

/// Spawns a process in its own process group (`posix_spawn` + `POSIX_SPAWN_SETPGROUP`, or `forkpty` for
/// the terminal Strategy). Doesn't touch the Ledger; `ProcessSupervisor` does.
public protocol ProcessSpawning: Sendable {
    func spawn(_ request: SpawnRequest) throws -> SpawnedProcess
}

/// Persistent record of the processes we started (docs/architecture/process-lifecycle.md).
public protocol ProcessLedger: Sendable {
    func record(_ entry: LedgerEntry) async throws
    /// Removes the entry with the same Session and pid. No-op if absent.
    func remove(_ entry: LedgerEntry) async throws
    func entries() async throws -> [LedgerEntry]
}

public struct SpawnError: Error, Sendable, CustomStringConvertible {
    public var operation: String
    public var code: Int32
    public var description: String { "\(operation) failed: \(String(cString: strerror(code))) (\(code))" }
}
