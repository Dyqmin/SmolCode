import AppCore
import AppKit
import Foundation
import Processes
import SwiftTerm

/// Embedded terminal Strategy, the second Strategy (ADR 0007, 0027): interactive `claude` in a PTY,
/// rendered by SwiftTerm.
///
/// - The Runner owns `terminalView` for its whole lifetime (across restarts), so scrollback survives
///   SwiftUI view recreation and transcript ↔ terminal toggling. `TerminalSurface` hosts it.
/// - Terminal output is never parsed. The transcript comes from the JSONL; `RunnerState` and the Attention
///   state come from the TUI's program status (OSC 7501, parsed and answered by SwiftTerm; ADR 0164) through
///   `TerminalAttentionCenter`: needs you → `awaitingApproval`, working → `running`, done or idle → `idle`.
/// - `send` types a line into the TUI, only while the terminal is visible and the Session idle (ADR 0009).
@MainActor
public final class EmbeddedTerminalRunner: SessionRunner {
    /// Scrollback cap in lines (docs/architecture/runners.md). The transcript keeps the full history; this
    /// is short-term context. ~2,000 lines × 120 columns stays at a few MB per terminal (memory budget,
    /// ADR 0012).
    public static let scrollbackLines = 2_000

    public let capabilities: StrategyCapabilities = .embeddedTerminal
    public let state: AsyncStream<RunnerState>
    public private(set) var currentState: RunnerState = .exited(status: nil)
    public private(set) var lastActivity: ContinuousClock.Instant
    public private(set) var sessionID: SessionID?

    /// The terminal, owned by the Runner. Hosted by `TerminalSurface`; don't add it to views directly.
    public let terminalView: TerminalView

    private let stateContinuation: AsyncStream<RunnerState>.Continuation
    private let launcher: any TerminalLaunching
    private let lock: any SessionLocking
    private let attentionCenter: TerminalAttentionCenter?
    private let now: @Sendable () -> ContinuousClock.Instant
    private let bridge = TerminalBridge()
    /// Used when there is no center (tests): the Runner still needs the state for `RunnerState`.
    private var localTracker = ProgramStatusTracker()

    private var connection: (any TerminalConnection)?
    private var lease: SessionLease?
    private var launch: SessionLaunch?
    private var sawPrompt = false
    private var pumpTask: Task<Void, Never>?
    private var generation = 0

    /// Extra flags for each spawn, asked for again on every start (per-Session MCP).
    public var launchArguments: @MainActor (SessionID) -> [String] = { _ in [] }

    public init(launcher: any TerminalLaunching, lock: any SessionLocking,
                attentionCenter: TerminalAttentionCenter? = nil,
                now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.launcher = launcher
        self.lock = lock
        self.attentionCenter = attentionCenter
        self.now = now
        lastActivity = now()
        (state, stateContinuation) = AsyncStream.makeStream(of: RunnerState.self)
        var options = TerminalOptions.default
        options.scrollback = Self.scrollbackLines
        terminalView = TerminalView(frame: .zero, font: nil, options: options)
        // Option types characters (ą, ę, …) as on any Mac text field instead of acting as Meta.
        terminalView.optionAsMetaKey = false
        terminalView.terminalDelegate = bridge
        bridge.onInput = { [weak self] bytes in self?.userTyped(bytes) }
        bridge.onResize = { [weak self] columns, rows in self?.connection?.resize(columns: columns, rows: rows) }
        bridge.onProgramStatus = { [weak self] root in self?.programStatus(root) }
    }

    isolated deinit {
        pumpTask?.cancel()
        stateContinuation.finish()
    }

    /// What to pass to `start` to continue this Session after the process ended: `--resume` once a prompt
    /// was submitted (the JSONL exists), otherwise the original launch.
    public var nextLaunch: SessionLaunch? {
        guard let launch else { return nil }
        if sawPrompt {
            switch launch {
            case .new(let id), .fork(let id, _, _), .rewind(let id, _): return .resume(id)  // the JSONL exists now
            case .resume: break
            }
        }
        return launch
    }

    public var isProcessRunning: Bool { connection != nil }
    public private(set) var isStopping = false

    /// The terminal is in a window and not hidden.
    public var isTerminalVisible: Bool {
        terminalView.window != nil && !terminalView.isHiddenOrHasHiddenAncestor
    }

    // MARK: - SessionRunner

    public func start(_ launch: SessionLaunch, cwd: URL) async throws { try await start(launch, cwd: cwd, prompt: nil) }

    /// `prompt`: for the TUI to run once it's ready, passed as the positional prompt argument
    /// (`claude --resume <id> "/doctor"`), so it never lands in a startup dialog (the folder trust prompt).
    /// Unverified that every built-in runs this way (review notes, step 20).
    public func start(_ launch: SessionLaunch, cwd: URL, prompt: String?) async throws {
        let session = launch.sessionID
        guard connection == nil else { throw RunnerError.alreadyRunning(sessionID ?? session) }
        let lease: SessionLease
        switch try lock.acquire(session) {
        case .acquired(let l): lease = l
        case .viewOnly(let reason): throw RunnerError.sessionLocked(session, reason)
        }
        // Records of an earlier process don't describe this one.
        terminalView.clearProgramStatus()
        // Flags first (they end with a non-variadic flag), then the positional initial prompt.
        let initial = launchArguments(session) + (prompt.map { [$0] } ?? [])
        let command = TerminalCommand(launch: launch, cwd: cwd, columns: bridge.columns, rows: bridge.rows,
                                      extraArguments: initial)
        let connection: any TerminalConnection
        do {
            connection = try await launcher.launch(command)
        } catch {
            lease.release()
            throw error
        }
        generation += 1
        self.connection = connection
        self.lease = lease
        self.launch = launch
        if case .resume = launch { sawPrompt = true }
        sessionID = session
        touch()
        setState(.idle)
        let generation = generation
        pumpTask = Task { [weak self] in
            for await chunk in connection.output {
                guard let self else { return }
                self.terminalView.feed(byteArray: chunk[...])
                self.touch()
            }
            let status = await connection.waitForExit()
            self?.processExited(status, generation: generation)
        }
    }

    /// Types `prompt` plus Return into the TUI (terminal fallback commands, ADR 0014). Only while the
    /// terminal is visible and the Session idle: the app never types into a hidden or busy terminal.
    public func send(_ prompt: String) async throws {
        guard let connection else { throw RunnerError.notRunning(nil) }
        guard isTerminalVisible else { throw RunnerError.terminalNotVisible }
        guard currentState == .idle else { throw RunnerError.sessionBusy }
        connection.write(Array(prompt.utf8) + [0x0d])
        touch()
    }

    /// SIGINT to the process group. (Esc in the TUI is the user's own path.)
    public func interrupt() async throws {
        guard let connection else { throw RunnerError.notRunning(nil) }
        connection.interrupt()
        touch()
    }

    /// Closes the PTY (SIGHUP), then stops the group (SIGTERM → SIGKILL) and releases the Session lock.
    public func shutdown() async {
        guard let connection else { return }
        isStopping = true
        // This process's: another may have started by the time a second caller goes on.
        let generation = generation, pump = pumpTask
        await connection.terminate()
        let status = await connection.waitForExit()
        await pump?.value
        processExited(status, generation: generation)
    }

    // MARK: - Events

    private func userTyped(_ bytes: [UInt8]) {
        guard let connection else { return }
        connection.write(bytes)
        touch()
    }

    /// The TUI's root program status record changed (nil: none).
    private func programStatus(_ root: TerminalProgramStatusState?) {
        guard connection != nil, let sessionID else { return }
        touch()
        // A turn ran, so the JSONL exists and a restart resumes it.
        if root == .working || root == .done { sawPrompt = true }
        let attention: AttentionState
        if let attentionCenter { attention = attentionCenter.receive(root, for: sessionID) }
        else { attention = localTracker.apply(root) }
        switch attention {
        case .needsYou: setState(.awaitingApproval)
        case .working: setState(.running)
        case .doneUnreviewed, .idle: setState(.idle)
        }
    }

    private func processExited(_ status: ExitStatus?, generation: Int) {
        guard generation == self.generation, connection != nil else { return }
        connection = nil
        isStopping = false
        pumpTask = nil
        lease?.release()
        lease = nil
        if let sessionID { attentionCenter?.processEnded(sessionID) }
        localTracker.processEnded()
        // Leave the terminal usable for the next start: the TUI may have left modes on (mouse reporting,
        // bracketed paste, hidden cursor, alternate screen). Scrollback stays.
        terminalView.feed(text: "\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l\u{1b}[?1006l\u{1b}[?2004l\u{1b}[?1049l\u{1b}[!p\r\n")
        touch()
        let code: Int32? = if case .exited(let c) = status { c } else { nil }
        setState(.exited(status: code))
    }

    private func setState(_ new: RunnerState) {
        guard new != currentState else { return }
        currentState = new
        stateContinuation.yield(new)
    }

    private func touch() { lastActivity = now() }
}
