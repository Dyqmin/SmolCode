import AppCore
import AppKit
import Foundation
import SwiftTerm

/// Embedded terminal Strategy, the second Strategy (ADR 0027): interactive `claude` in a PTY, rendered by SwiftTerm.
/// The Runner owns the terminal view so scrollback survives SwiftUI view recreation.
/// Terminal output is never parsed; the transcript comes from the JSONL.
@MainActor
public final class EmbeddedTerminalRunner: SessionRunner {
    public let capabilities: StrategyCapabilities = .embeddedTerminal
    public let state: AsyncStream<RunnerState>
    public private(set) var currentState: RunnerState = .exited(status: nil)
    public private(set) var lastActivity: ContinuousClock.Instant = .now
    public private(set) var sessionID: SessionID?
    private let stateContinuation: AsyncStream<RunnerState>.Continuation

    /// Created lazily, owned for the Runner's lifetime, handed to SwiftUI by `NSViewRepresentable`.
    public private(set) lazy var terminalView = TerminalView(frame: .zero)

    public init() {
        (state, stateContinuation) = AsyncStream.makeStream(of: RunnerState.self)
    }

    public func start(_ launch: SessionLaunch, cwd: URL) async throws { throw RunnerError.notImplemented }
    public func send(_ prompt: String) async throws { throw RunnerError.notImplemented }
    public func interrupt() async throws {}
    public func shutdown() async {}
}
