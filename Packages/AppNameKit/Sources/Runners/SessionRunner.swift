import AppCore
import Foundation

/// One Strategy for running a Session. The UI adapts to `capabilities`, never to the concrete type.
/// MainActor-isolated because the UI drives it and the terminal Strategy owns an AppKit view.
@MainActor
public protocol SessionRunner: AnyObject {
    var capabilities: StrategyCapabilities { get }
    var state: AsyncStream<RunnerState> { get }  // idle, running, awaitingApproval, exited
    func start(sessionID: String?, cwd: URL) async throws
    func send(_ prompt: String) async throws
    func interrupt()                              // stop the current turn (headless: control message; terminal: SIGINT)
    func shutdown()                               // kill the whole process group
}

public enum RunnerError: Error, Sendable {
    case notImplemented
    case sessionLocked(SessionID)
}

/// Never let two processes run the same Session (docs/architecture/runners.md).
public protocol SessionLocking: Sendable {
    func acquire(_ session: SessionID) async throws
    func release(_ session: SessionID) async
}
