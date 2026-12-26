import AppCore
import Foundation
import Testing
@testable import Runners

/// Claude Code's `/goal` through `HeadlessRunner` (message shapes: cli-facts.md, "Goals").
@MainActor
struct ClaudeGoalTests {
    final class Seen { var events: [RunnerEvent] = []; var task: Task<Void, Never>? }
    let launcher = InMemoryLauncher(), seen = Seen(), runner: HeadlessRunner, dir: URL

    init() throws {
        dir = try makeTempDir()
        runner = HeadlessRunner(launcher: launcher, lock: try makeLock(dir))
        let seen = seen
        seen.task = runner.observe { seen.events.append($0) }
    }

    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<400 { if done() { return }; try await Task.sleep(for: .milliseconds(5)) }
        Issue.record("timed out: \(what)")
        throw CancellationError()
    }
    private func emit(_ line: String) { launcher.connection.emit(line) }
    private func tool() { emit(#"{"type":"assistant","message":{"id":"m","content":[{"type":"tool_use","id":"t","name":"Bash","input":{}}]}}"#) }
    private func notYet(_ why: String) { emit(#"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"Stop hook feedback:\n[G]: \#(why)"}]}}"#) }
    private func result(_ text: String, error: Bool = false) { emit(#"{"type":"result","subtype":"success","is_error":\#(error),"result":"\#(text)"}"#) }
    private var clears: Int { launcher.connection.written.count { $0.contains("/goal clear") } }
    private var goals: [GoalEvent] { seen.events.compactMap { if case .goal(let g) = $0 { g } else { nil } } }
    private var results: [String?] { seen.events.compactMap { if case .turnEnded(let r) = $0 { r.result } else { nil } } }
    private func pursue() async throws {
        try await runner.start(.new(SessionID("s")), cwd: dir)
        try await runner.pursue("G", resuming: false)
    }

    @Test func aGoalIsMetInOneTurn() async throws {
        try await pursue()
        #expect(launcher.connection.written.last?.contains(#"\/goal G"#) == true || launcher.connection.written.last?.contains("/goal G") == true)
        tool()
        notYet("two tests fail")
        tool()
        result("Done")
        try await wait("met") { runner.currentState == .idle && results == ["Done"] }
        #expect(goals == [.turn(note: nil), .turn(note: "two tests fail"), .halted(.met)] && clears == 0)
    }

    /// The CLI keeps a stopped goal: it's cleared, and the app hears nothing of that.
    @Test func stoppingClearsTheGoal() async throws {
        try await pursue()
        tool()
        try await runner.interrupt()
        #expect(clears == 1)
        result("")
        try await Task.sleep(for: .milliseconds(30))
        #expect(runner.currentState != .idle)  // not before the goal is gone: a message now would set it off again
        emit(#"{"type":"system","subtype":"init","session_id":"s"}"#)
        emit(#"{"type":"assistant","message":{"id":"x","model":"<synthetic>","content":[{"type":"text","text":"Goal cleared: G"}]}}"#)
        result("Goal cleared: G")
        try await wait("idle") { runner.currentState == .idle && results == [""] }
        #expect(goals == [.turn(note: nil), .halted(.stopped)])
        #expect(!seen.events.contains { if case .claude(.assistant(let m)) = $0 { m.messageID == "x" } else { false } })
    }

    @Test func onlyTalkingPausesIt() async throws {
        try await pursue()
        for _ in 1...3 { notYet("no") }
        try await wait("clear") { clears == 1 }
        result("I can't")
        result("Goal cleared: G")
        try await wait("halted") { goals.last == .halted(.noProgress) && runner.currentState == .idle }
    }

    /// The CLI's own limit ends the turn with the goal still set; so does a failed turn.
    @Test(arguments: [true, false]) func whatEndsItFromOutsideClearsIt(cap: Bool) async throws {
        try await pursue()
        tool()
        if cap { emit(#"{"type":"system","subtype":"notification","key":"stop-hook-block-cap","text":"…"}"#) }
        result("x", error: !cap)
        try await wait("clear") { clears == 1 }
        result("Goal cleared: G")
        try await wait("halted") { goals.last == .halted(cap ? .noProgress : .failed("x")) && results == ["x"] }
    }

    /// `--resume` brings an active goal back: it goes before the first message, unseen.
    @Test func aStoredGoalIsClearedUnseen() async throws {
        try await runner.start(.resume(SessionID("s")), cwd: dir)
        let clearing = Task { try await runner.clearStoredGoal() }
        try await wait("clear") { clears == 1 }
        // The CLI starts only once the app's MCP servers have answered it.
        emit(#"{"type":"control_request","request_id":"mcp-1","request":{"subtype":"mcp_message","server_name":"x","message":{"jsonrpc":"2.0","id":1,"method":"initialize"}}}"#)
        try await wait("answer") { launcher.connection.written.contains { $0.contains("mcp-1") } }
        emit(#"{"type":"system","subtype":"init","session_id":"s"}"#)
        result("Goal cleared: G")
        try await clearing.value
        #expect(runner.currentState == .idle && results.isEmpty && goals.isEmpty)
        try await runner.send("hi")
        result("hello")
        try await wait("reply") { results == ["hello"] }
    }

    /// A Stop hook of the user's own isn't the goal's.
    @Test func otherHooksAreNoGoalTurns() async throws {
        try await pursue()
        emit(#"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"Stop hook feedback:\n[lint.sh]: unused import"}]}}"#)
        result("Done")
        try await wait("met") { goals == [.turn(note: nil), .halted(.met)] }
    }
}
