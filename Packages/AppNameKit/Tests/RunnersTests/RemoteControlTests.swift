import AppCore
import Foundation
import Testing
@testable import Runners

// Remote Control (ADR 0064). Lines are synthetic, shaped like the 2026-11-28 probe (cli-facts "Remote Control").

@Test func decodesBridgeStateAndCancelLines() {
    let ready = HeadlessEvent(line: #"{"type":"system","subtype":"bridge_state","state":"ready","uuid":"u1","session_id":"s"}"#)
    #expect(ready == .bridgeState(BridgeState(state: "ready")))
    let failed = HeadlessEvent(line: #"{"type":"system","subtype":"bridge_state","state":"failed","detail":"no network","failure_kind":"transient"}"#)
    #expect(failed == .bridgeState(BridgeState(state: "failed", detail: "no network", failureKind: "transient")))
    #expect(HeadlessEvent(line: #"{"type":"control_cancel_request","request_id":"r9"}"#) == .controlCancel(requestID: "r9"))
}

@MainActor
@Test func turningRemoteControlOnReturnsTheLink() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let launcher = InMemoryLauncher()
    let runner = HeadlessRunner(launcher: launcher, lock: try makeLock(dir), makeRequestID: { "rc-1" })
    #expect(runner.capabilities.contains(.remoteControl))
    try await runner.start(.resume(SessionID("3e5bd222-7470-57e2-9f0f-4217084f5a35")), cwd: dir)
    let connection = launcher.connection
    Task { @MainActor in
        while connection.written.isEmpty { await Task.yield() }
        connection.emit(#"{"type":"control_response","response":{"subtype":"success","request_id":"rc-1","response":{"session_url":"https://claude.ai/code/session_x","connect_url":"https://claude.ai/code?environment=","environment_id":"","bridge_epoch":1,"bridge_session_id":"cse_x"}}}"#)
    }
    let link = try await runner.setRemoteControl(true)
    #expect(link?.sessionURL.absoluteString == "https://claude.ai/code/session_x")
    #expect(link?.bridgeSessionID == "cse_x")
    let sent = try JSONDecoder().decode(JSONValue.self, from: Data(connection.written[0].utf8))
    #expect(sent["request"]?["subtype"] == "remote_control" && sent["request"]?["enabled"] == .bool(true))
    await runner.shutdown()
}

@MainActor
@Test func aCancelledApprovalLeavesThePendingList() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let launcher = InMemoryLauncher()
    let runner = HeadlessRunner(launcher: launcher, lock: try makeLock(dir))
    try await runner.start(.resume(SessionID("3e5bd222-7470-57e2-9f0f-4217084f5a35")), cwd: dir)
    try await runner.send("go")
    var events = runner.events.makeAsyncIterator()
    launcher.connection.emit(#"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"ls"},"tool_use_id":"t1"}}"#)
    _ = await events.next(isolation: MainActor.shared)
    #expect(runner.currentState == .awaitingApproval)
    launcher.connection.emit(#"{"type":"control_cancel_request","request_id":"r1"}"#)
    _ = await events.next(isolation: MainActor.shared)
    #expect(runner.pendingRequests.isEmpty && runner.currentState == .running)
    await runner.shutdown()
}

@Test func pinnedRunnersAreNeverTimedOutOrEvicted() {
    let t0 = ContinuousClock.now
    let policy = RunnerPolicy(idleTimeout: .seconds(60), maxRunning: 2)
    let runners = [
        RunnerPolicy.Snapshot(session: SessionID("remote"), state: .idle, lastActivity: t0, pinned: true),
        RunnerPolicy.Snapshot(session: SessionID("plain"), state: .idle, lastActivity: t0 + .seconds(5)),
    ]
    #expect(policy.idleTimedOut(runners, now: t0 + .seconds(600)) == [SessionID("plain")])
    #expect(policy.admit(SessionID("new"), among: runners) == .evict([SessionID("plain")]))
    let onlyPinned = [runners[0], RunnerPolicy.Snapshot(session: SessionID("busy"), state: .running, lastActivity: t0)]
    #expect(policy.admit(SessionID("new"), among: onlyPinned) == .atCapacity(busy: [SessionID("remote"), SessionID("busy")]))
}
