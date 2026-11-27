import AppCore
import Foundation

/// What to spawn. Every spawn gets its own process group and the Marker env var.
public struct SpawnRequest: Sendable {
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]
    public var workingDirectory: URL
    public var session: SessionID

    public init(executable: URL, arguments: [String], environment: [String: String],
                workingDirectory: URL, session: SessionID) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.session = session
    }
}

/// One Ledger row: recorded on spawn, removed on confirmed exit.
public struct LedgerEntry: Sendable, Codable, Hashable {
    public var session: SessionID
    public var pgid: Int32
    public var pid: Int32
    /// Process start time, used to tell a live process from a reused PID.
    public var startTime: Date

    public init(session: SessionID, pgid: Int32, pid: Int32, startTime: Date) {
        self.session = session
        self.pgid = pgid
        self.pid = pid
        self.startTime = startTime
    }
}

/// Spawns `claude` (`posix_spawn` + `POSIX_SPAWN_SETPGROUP`, or `forkpty` for the terminal Strategy).
public protocol ProcessSpawning: Sendable {
    func spawn(_ request: SpawnRequest) throws -> LedgerEntry
}

/// Persistent record of the processes we started (docs/architecture/process-lifecycle.md).
public protocol ProcessLedger: Sendable {
    func record(_ entry: LedgerEntry) async throws
    func remove(_ entry: LedgerEntry) async throws
    func entries() async throws -> [LedgerEntry]
}
