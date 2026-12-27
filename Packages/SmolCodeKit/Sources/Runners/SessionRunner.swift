import AppCore
import Foundation

/// One Strategy for running a Session. The UI adapts to `capabilities`, never to the concrete type.
/// MainActor-isolated because the UI drives it and the terminal Strategy owns an AppKit view.
///
/// A Runner is reusable: after its process exits (idle timeout, shutdown, crash) `start` may be called
/// again, normally with `nextLaunch`. See docs/architecture/runners.md.
@MainActor
public protocol SessionRunner: AnyObject {
    var capabilities: StrategyCapabilities { get }
    /// Every state change (idle, running, awaitingApproval, exited). One consumer (the UI); the pool reads
    /// `currentState` instead.
    var state: AsyncStream<RunnerState> { get }
    var currentState: RunnerState { get }
    /// Last start, send, reply or CLI output. Drives the idle timeout and the LRU choice (`RunnerPolicy`).
    var lastActivity: ContinuousClock.Instant { get }
    /// Commands the agent started run on after their turn. They end with the process, so it counts as busy.
    var hasRunningCommands: Bool { get }
    /// `shutdown` was called and the process hasn't ended yet: it takes nothing more. True before `shutdown` first waits, as a start decides by
    /// it (`SessionLifecycle`, ADR 0233). No default: a Runner that forgot it would be sent prompts while it ends.
    var isStopping: Bool { get }
    /// The Session this Runner runs, once started.
    var sessionID: SessionID? { get }

    /// Takes the Session lock, then spawns. Throws `RunnerError.sessionLocked` if the Session is view-only.
    func start(_ launch: SessionLaunch, cwd: URL) async throws
    func send(_ prompt: String) async throws
    /// A prompt with images; only a Runner with `.imageInput` takes them (the others throw).
    func send(_ prompt: String, images: [PromptImage]) async throws
    /// Stops the current turn (headless: the `interrupt` control message; terminal: SIGINT). The process
    /// stays alive.
    func interrupt() async throws
    /// Stops the process (its whole group) and releases the Session lock. Several may call it: each waits for the process that ran when it did,
    /// and leaves one started since alone (`ShutdownContractTests`).
    func shutdown() async
}

public extension SessionRunner {
    var hasRunningCommands: Bool { false }

    /// Without `.imageInput` (the terminal: the TUI takes images only from its own paste) a prompt with images
    /// isn't sent.
    func send(_ prompt: String, images: [PromptImage]) async throws {
        guard images.isEmpty else { throw RunnerError.imagesUnsupported }
        try await send(prompt)
    }
}

/// How a Runner starts its Session.
public enum SessionLaunch: Sendable, Hashable {
    /// A new Session with an ID chosen by the app (`--session-id`), so the JSONL path, Ledger entry and
    /// Marker are known before the process starts.
    case new(SessionID)
    /// An existing Session (`--resume <id>`).
    case resume(SessionID)
    /// A fork of `from` under a new ID chosen by the app (`--resume <from> --fork-session --session-id <id>`),
    /// optionally cut after one message (`--resume-session-at`, hidden, `-p` only; cli-facts "Forks").
    case fork(SessionID, from: SessionID, at: String?)
    /// The same Session, continued from an earlier message (`--resume <id> --resume-session-at <uuid>`): a
    /// rewind or an edit (ADR 0059). The CLI appends a new branch; the old lines stay in the file.
    /// For Codex, `at` is the first turn to take away (`thread/revert`, ADR 0221).
    case rewind(SessionID, at: String)

    /// A new Session with a fresh lowercase UUID (the form the CLI uses).
    public static func newSession() -> SessionLaunch { .new(SessionID(UUID().uuidString.lowercased())) }

    static func forkArguments(_ id: SessionID, from: SessionID, at: String?) -> [String] {
        ["--resume", from.rawValue, "--fork-session", "--session-id", id.rawValue] + (at.map { ["--resume-session-at", $0] } ?? [])
    }

    static func rewindArguments(_ id: SessionID, at: String) -> [String] {
        ["--resume", id.rawValue, "--resume-session-at", at]
    }

    public var sessionID: SessionID {
        switch self { case .new(let id), .resume(let id), .fork(let id, _, _), .rewind(let id, _): id }
    }
}

public enum RunnerError: Error, Sendable, Equatable {
    case notImplemented
    /// Another process owns the Session: it opens view-only.
    case sessionLocked(SessionID, ViewOnlyReason)
    /// `start` while a process is already running.
    case alreadyRunning(SessionID)
    /// `send`, `respond` or `interrupt` without a running process. Carries the reason it ended, if known.
    case notRunning(HeadlessFailure?)
    /// `respond(to:)` for a request that isn't pending (already answered, or the turn ended).
    case unknownRequest(String)
    /// A control request the app sent (`set_model`, `get_context_usage`, …) failed, timed out or got no
    /// answer before the process exited: (subtype or request ID, reason).
    case controlFailed(String, String)
    /// Terminal `send` while the terminal isn't visible: the app never types into a hidden terminal (ADR 0009).
    case terminalNotVisible
    /// Terminal `send` while a turn runs or a prompt waits for the user.
    case sessionBusy
    /// A prompt with images for a Runner without `.imageInput`.
    case imagesUnsupported
}
