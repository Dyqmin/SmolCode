import AppCore
import Foundation

/// Headless Strategy, the default (ADR 0027): `claude -p` with stream-json behind the native composer.
/// Stream events become ephemeral in-flight rows, replaced by the JSONL entry with the same `uuid`.
@MainActor
public final class HeadlessRunner: SessionRunner {
    public let capabilities: StrategyCapabilities = [.streamingDeltas, .nativeApprovals, .nativeComposer]
    public let state: AsyncStream<RunnerState>
    private let stateContinuation: AsyncStream<RunnerState>.Continuation

    public init() {
        (state, stateContinuation) = AsyncStream.makeStream(of: RunnerState.self)
    }

    public func start(sessionID: String?, cwd: URL) async throws { throw RunnerError.notImplemented }
    public func send(_ prompt: String) async throws { throw RunnerError.notImplemented }
    public func interrupt() {}
    public func shutdown() { stateContinuation.finish() }
}
