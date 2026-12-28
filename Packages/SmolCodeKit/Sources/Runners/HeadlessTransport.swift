import AppCore
import Darwin
import Foundation
import Processes
import Synchronization

/// The headless command line (README Part 2, ADR 0027/0028).
public struct HeadlessCommand: Sendable, Equatable {
    public var launch: SessionLaunch
    public var cwd: URL
    /// Appended after the fixed flags (for example `--model`, `--mcp-config` in later milestones).
    public var extraArguments: [String]

    public init(launch: SessionLaunch, cwd: URL, extraArguments: [String] = []) {
        self.launch = launch
        self.cwd = cwd
        self.extraArguments = extraArguments
    }

    /// The hidden flag that routes approvals over the control channel (cli-facts, "Flags").
    public static let permissionPromptToolFlag = "--permission-prompt-tool"

    /// Headless runs save file checkpoints, so "Restore code" can rewind them later (`--rewind-files`).
    /// `-p` saves none without this (cli-facts, "Rewind"; ADR 0059). They also get the task tools
    /// (`TaskCreate`, `TaskUpdate`, …), which current models only have when opted in, like the desktop app does
    /// (cli-facts, "Task lists"; ADR 0104). The last one turns off the CLI's limit on a silent call to an App tool:
    /// `start_session` stays open until the user answers its card (cli-facts, "MCP servers hosted by the app"; ADR 0205).
    public static let environment = ["CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING": "1", "CLAUDE_CODE_ENABLE_TODO_TOOLS": "1",
                                     "CLAUDE_CODE_SDK_MCP_TOOL_IDLE_TIMEOUT": "0"]

    public var arguments: [String] {
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--include-partial-messages", Self.permissionPromptToolFlag, "stdio"]
        switch launch {
        case .new(let id): args += ["--session-id", id.rawValue]
        case .resume(let id): args += ["--resume", id.rawValue]
        case .fork(let id, let from, let at): args += SessionLaunch.forkArguments(id, from: from, at: at)
        case .rewind(let id, let at): args += SessionLaunch.rewindArguments(id, at: at)
        }
        return args + extraArguments
    }
}

/// Starts a headless `claude` process. Injectable so tests replay recorded streams without the real CLI.
public protocol HeadlessLaunching: Sendable {
    func launch(_ command: HeadlessCommand) async throws -> any HeadlessConnection
}

/// A running headless process: stdout lines in, stdin lines out.
public protocol HeadlessConnection: Sendable {
    /// stdout, split into lines (without the newline). Finishes at EOF.
    var stdoutLines: AsyncStream<String> { get }
    /// Writes one line plus a newline to stdin.
    func write(_ line: String) async throws
    /// Closes stdin; `claude -p` exits once stdin closes (cli-facts).
    func closeInput() async
    /// Waits for the process to exit. Returns its status and the tail of stderr.
    func waitForExit() async -> HeadlessExit
    /// Stops the process group (SIGTERM, grace, SIGKILL) and waits for it.
    func terminate() async
}

public struct HeadlessExit: Sendable, Equatable {
    public var status: ExitStatus?
    /// The last few KB of stderr.
    public var stderr: String

    public init(status: ExitStatus?, stderr: String) {
        self.status = status
        self.stderr = stderr
    }
}

/// Why a headless process ended unexpectedly. Never silently worked around (CLAUDE.md).
public enum HeadlessFailure: Sendable, Equatable, Error {
    /// The CLI rejected the hidden `--permission-prompt-tool` flag (`error: unknown option …`). Without it
    /// `-p` silently denies every tool that needs permission, so the Runner doesn't start without it.
    case permissionPromptToolRejected(stderr: String)
    /// Some other flag was rejected (`error: unknown option …`).
    case unknownOption(stderr: String)
    /// The process exited before writing anything to stdout, with a non-zero status.
    case exitedBeforeOutput(status: ExitStatus?, stderr: String)
    /// The process ended by itself in the middle of a turn, whatever its status.
    case exitedDuringTurn(status: ExitStatus?, stderr: String)

    /// Classifies an exit. Nil for an ordinary exit (stdin closed, shutdown, after output).
    static func classify(_ exit: HeadlessExit, sawOutput: Bool) -> HeadlessFailure? {
        guard !sawOutput, exit.status != .exited(code: 0) else { return nil }
        // CLI 2.1.332: `error: unknown option '--x'` on stderr, exit 1, nothing on stdout (cli-facts).
        if exit.stderr.contains("unknown option") {
            return exit.stderr.contains(HeadlessCommand.permissionPromptToolFlag)
                ? .permissionPromptToolRejected(stderr: exit.stderr)
                : .unknownOption(stderr: exit.stderr)
        }
        if case .signaled = exit.status { return nil } // stopped by us
        return .exitedBeforeOutput(status: exit.status, stderr: exit.stderr)
    }
}

// MARK: - Real process

/// Spawns `claude` through `ProcessSupervisor` (process group, Marker, Ledger, scrubbed environment).
public struct SupervisedHeadlessLauncher: HeadlessLaunching {
    public var supervisor: ProcessSupervisor
    public var executable: URL
    public var environment: [String: String]
    /// The Account's variables (`CLAUDE_CONFIG_DIR`; ADR 0109), set after scrubbing.
    public var accountEnvironment: [String: String]

    public init(supervisor: ProcessSupervisor, executable: URL,
                environment: [String: String] = ProcessInfo.processInfo.environment,
                accountEnvironment: [String: String] = [:]) {
        self.supervisor = supervisor
        self.executable = executable
        self.environment = environment
        self.accountEnvironment = accountEnvironment
    }

    public func launch(_ command: HeadlessCommand) async throws -> any HeadlessConnection {
        let request = SpawnRequest(executable: executable, arguments: command.arguments, environment: environment,
                                   addedEnvironment: HeadlessCommand.environment.merging(accountEnvironment) { $1 }, workingDirectory: command.cwd, session: command.launch.sessionID,
                                   io: .pipes(stdin: .pipe))
        let process = try await supervisor.start(request)
        return ProcessHeadlessConnection(process: process, supervisor: supervisor)
    }
}
