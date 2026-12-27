import AppCore
import Foundation
import Processes
import Synchronization
import Testing
@testable import Runners

/// What a start relies on when it waits for a stop (ADR 0233), for each Runner: a shutdown is known at once, can be waited for by several, and
/// leaves a later process alone.
@MainActor
struct ShutdownContractTests {
    /// Holds up the second caller of a process's `terminate`, as when another waiter resumes first and starts again.
    final class Gate: Sendable {
        private let state = Mutex((calls: 0, open: false))
        var calls: Int { state.withLock { $0.calls } }
        func open() { state.withLock { $0.open = true } }
        func pass() async {
            let isSecond = state.withLock { $0.calls += 1; return $0.calls == 2 }
            for _ in 0..<1000 where isSecond && !state.withLock({ $0.open }) { try? await Task.sleep(for: .milliseconds(2)) }  // ends in any case
        }
    }

    final class Headless: HeadlessConnection {
        let base = InMemoryConnection(), gate: Gate
        init(_ gate: Gate) { self.gate = gate }
        var stdoutLines: AsyncStream<String> { base.stdoutLines }
        func write(_ line: String) async throws {
            try await base.write(line)
            // Codex asks for a thread before it's started.
            guard let j = try? json(line), let id = j["id"]?.doubleValue, let method = j["method"]?.stringValue else { return }
            base.emit(#"{"id":\#(Int(id)),"result":\#(method.hasPrefix("thread/") ? #"{"thread":{"id":"t"},"goal":null}"# : "{}")}"#)
        }
        func closeInput() async { await base.closeInput() }
        func waitForExit() async -> HeadlessExit { await base.waitForExit() }
        func terminate() async { await gate.pass(); await base.terminate() }
    }

    final class Terminal: TerminalConnection {
        let base = InMemoryTerminal(), gate: Gate
        init(_ gate: Gate) { self.gate = gate }
        var output: AsyncStream<[UInt8]> { base.output }
        func write(_ bytes: [UInt8]) { base.write(bytes) }
        func resize(columns: UInt16, rows: UInt16) {}
        func interrupt() {}
        func waitForExit() async -> Processes.ExitStatus? { await base.waitForExit() }
        func terminate() async { await gate.pass(); await base.terminate() }
    }

    struct Launcher: HeadlessLaunching, TerminalLaunching, CodexLaunching {
        let gate: Gate
        func launch(_ command: HeadlessCommand) async throws -> any HeadlessConnection { Headless(gate) }
        func launch(_ command: TerminalCommand) async throws -> any TerminalConnection { Terminal(gate) }
        func launch(session: SessionID, cwd: URL) async throws -> any HeadlessConnection { Headless(gate) }
    }

    enum Kind: CaseIterable { case claude, codex, terminal }

    @Test(.timeLimit(.minutes(1)), arguments: Kind.allCases) func aShutdownLeavesALaterProcessAlone(_ kind: Kind) async throws {
        let dir = try makeTempDir(), gate = Gate(), launcher = Launcher(gate: gate), lock = try makeLock(dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let runner: any SessionRunner = switch kind {
        case .claude: HeadlessRunner(launcher: launcher, lock: lock)
        case .codex: CodexRunner(launcher: launcher, lock: lock)
        case .terminal: EmbeddedTerminalRunner(launcher: launcher, lock: lock)
        }
        func isUp() -> Bool { if case .exited = runner.currentState { false } else { true } }
        let id = SessionID("s")
        try await runner.start(.new(id), cwd: dir)
        #expect(isUp() && !runner.isStopping)

        let first = Task { await runner.shutdown() }
        await Task.yield()
        #expect(runner.isStopping)  // before it has waited for anything
        var secondIsOver = false
        let second = Task { await runner.shutdown(); secondIsOver = true }
        await first.value
        #expect(!isUp() && !runner.isStopping)
        #expect(await eventually { gate.calls == 2 })

        try await runner.start(.resume(id), cwd: dir)
        gate.open()
        #expect(await eventually(.seconds(2)) { secondIsOver })
        #expect(isUp() && !runner.isStopping)
        await runner.shutdown()
        #expect(!isUp())
        await second.value
    }
}
