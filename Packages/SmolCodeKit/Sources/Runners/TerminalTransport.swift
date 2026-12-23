import AppCore
import Darwin
import Foundation
import Processes
import Synchronization

/// The interactive command line (terminal Strategy, ADR 0007): `claude --session-id <id>` (new) or
/// `claude --resume <id>`. Its state comes from OSC 7501 in the PTY (ADR 0164), so nothing is injected.
public struct TerminalCommand: Sendable, Equatable {
    public var launch: SessionLaunch
    public var cwd: URL
    public var columns: UInt16
    public var rows: UInt16
    public var extraArguments: [String]

    public init(launch: SessionLaunch, cwd: URL, columns: UInt16 = 80,
                rows: UInt16 = 24, extraArguments: [String] = []) {
        self.launch = launch
        self.cwd = cwd
        self.columns = columns
        self.rows = rows
        self.extraArguments = extraArguments
    }

    public var arguments: [String] {
        var args: [String]
        switch launch {
        case .new(let id): args = ["--session-id", id.rawValue]
        case .resume(let id): args = ["--resume", id.rawValue]
        // `--resume-session-at` is `-p` only: the app starts forks from a message headless, and if one ever
        // reaches the terminal the CLI refuses it visibly rather than forking the whole Session.
        case .fork(let id, let from, let at): args = SessionLaunch.forkArguments(id, from: from, at: at)
        // Rewinds also start headless only; the same refusal applies.
        case .rewind(let id, let at): args = SessionLaunch.rewindArguments(id, at: at)
        }
        return args + extraArguments
    }
}

/// Starts an interactive `claude` in a PTY. Injectable so tests use a fake script or an in-memory PTY.
public protocol TerminalLaunching: Sendable {
    func launch(_ command: TerminalCommand) async throws -> any TerminalConnection
}

/// A running interactive process behind a PTY.
public protocol TerminalConnection: Sendable {
    /// Output chunks in order. Finishes when the PTY hangs up or is closed.
    var output: AsyncStream<[UInt8]> { get }
    /// Writes the user's input, in call order.
    func write(_ bytes: [UInt8])
    func resize(columns: UInt16, rows: UInt16)
    /// SIGINT to the process group.
    func interrupt()
    func waitForExit() async -> ExitStatus?
    /// Closes the PTY master (SIGHUP), waits briefly, then stops the group (SIGTERM, grace, SIGKILL).
    func terminate() async
    /// Whether a program other than the spawned process itself is in the terminal's foreground.
    var runsProgram: Bool { get }
}

extension TerminalConnection {
    public var runsProgram: Bool { false }
}

/// The terminal environment: the app may have been started from another terminal (inheriting its
/// identity) or from Finder (no locale).
enum TerminalEnvironment {
    static let removed: Set<String> = ["TERM_PROGRAM", "TERM_PROGRAM_VERSION", "TERM_SESSION_ID",
                                       "ITERM_SESSION_ID", "ITERM_PROFILE", "COLORFGBG", "LC_TERMINAL",
                                       "LC_TERMINAL_VERSION"]

    static func prepare(_ base: [String: String]) -> [String: String] {
        var env = base.filter { !removed.contains($0.key) }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        if env["LANG"] == nil, env["LC_ALL"] == nil, env["LC_CTYPE"] == nil { env["LANG"] = "en_US.UTF-8" }
        return env
    }
}

/// Spawns `claude` in a PTY through `ProcessSupervisor` (session leader, Marker, Ledger, scrubbed environment).
public struct SupervisedTerminalLauncher: TerminalLaunching {
    public var supervisor: ProcessSupervisor
    public var executable: URL
    public var environment: [String: String]
    /// The Account's variables (`CLAUDE_CONFIG_DIR`; ADR 0109), set after scrubbing.
    public var accountEnvironment: [String: String]
    /// How long `terminate` waits after SIGHUP before SIGTERM.
    public var hangUpGrace: Duration

    public init(supervisor: ProcessSupervisor, executable: URL,
                environment: [String: String] = ProcessInfo.processInfo.environment,
                accountEnvironment: [String: String] = [:],
                hangUpGrace: Duration = .seconds(1)) {
        self.supervisor = supervisor
        self.executable = executable
        self.environment = environment
        self.accountEnvironment = accountEnvironment
        self.hangUpGrace = hangUpGrace
    }

    public func launch(_ command: TerminalCommand) async throws -> any TerminalConnection {
        let request = SpawnRequest(executable: executable, arguments: command.arguments,
                                   environment: TerminalEnvironment.prepare(environment),
                                   addedEnvironment: accountEnvironment,
                                   workingDirectory: command.cwd, session: command.launch.sessionID,
                                   io: .pty(columns: command.columns, rows: command.rows))
        let process = try await supervisor.start(request)
        return ProcessTerminalConnection(process: process, supervisor: supervisor, hangUpGrace: hangUpGrace)
    }
}

final class ProcessTerminalConnection: TerminalConnection {
    let output: AsyncStream<[UInt8]>
    private let process: SpawnedProcess
    private let supervisor: ProcessSupervisor
    private let master: PseudoTerminal
    private let hangUpGrace: Duration
    private let writeQueue = DispatchQueue(label: "Runners.pty.write")

    init(process: SpawnedProcess, supervisor: ProcessSupervisor, hangUpGrace: Duration) {
        guard case .pty(let master) = process.io else { fatalError("pty expected") }
        self.process = process
        self.supervisor = supervisor
        self.master = master
        self.hangUpGrace = hangUpGrace
        let (output, continuation) = AsyncStream.makeStream(of: [UInt8].self)
        self.output = output
        master.startReading { continuation.yield($0) } onEnd: { continuation.finish() }
    }

    func write(_ bytes: [UInt8]) {
        writeQueue.async { [master] in try? master.write(bytes) }
    }

    func resize(columns: UInt16, rows: UInt16) {
        try? master.resize(columns: columns, rows: rows)
    }

    func interrupt() {
        let pgid = process.pgid
        guard pgid > 1, pgid != getpgrp(), process.exitStatus == nil else { return }
        killpg(pgid, SIGINT)
    }

    var runsProgram: Bool { master.foregroundProcessGroup.map { $0 != process.pgid } ?? false }

    func waitForExit() async -> ExitStatus? { await process.waitForExit() }

    func terminate() async {
        // Step 0 of the shutdown: closing the master sends SIGHUP (docs/architecture/process-lifecycle.md).
        master.close()
        // Wait for the exit or the grace, whichever is first (a task group would wait for the slower child).
        let process = process, grace = hangUpGrace
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(continuation)
            Task { _ = await process.waitForExit(); once.resume() }
            Task { try? await Task.sleep(for: grace); once.resume() }
        }
        // After an exit this only stops what's left in the group and confirms the Ledger cleanup.
        await supervisor.stop(process.entry.session)
        _ = await process.waitForExit()
    }
}
