import AppCore
import Foundation
import ReadModel
import Runners
import TestFixtures
import Testing
@testable import AppUI

@MainActor
struct SessionRuntimeTests {
    private func runtime() async throws -> (SessionRuntime, InMemoryConnection) {
        let launcher = InMemoryLauncher()
        let dir = FileManager.default.temporaryDirectory.appending(path: "rt-\(UUID().uuidString)")
        let lock = FileSessionLock(locksDirectory: dir, registry: LiveSessionRegistry(directory: dir.appending(path: "none")))
        let runner = HeadlessRunner(launcher: launcher, lock: lock)
        let id = SessionID("11111111-2222-3333-4444-555555555555")
        let rt = SessionRuntime(sessionID: id, cwd: dir, runner: runner)
        try await runner.start(.new(id), cwd: dir)
        return (rt, launcher.connection)
    }

    private func settle() async { for _ in 0..<20 { await Task.yield() } ; try? await Task.sleep(for: .milliseconds(30)) }

    @Test func streamBecomesInFlightRowsThenReconcilesAway() async throws {
        let (rt, conn) = try await runtime()
        await rt.send("hi", promptRows: 0)
        let lines = try String(contentsOf: Fixtures.streams.appending(path: "headless-turn.jsonl"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        // Up to the first assistant line: text is streaming.
        let firstAssistant = try #require(lines.firstIndex { $0.contains("\"type\":\"assistant\"") })
        for l in lines[..<firstAssistant] { conn.emit(l) }
        await settle()
        #expect(rt.state == .running)
        #expect(!rt.inFlight.isEmpty)
        #expect(rt.pendingPrompt == "hi")
        for l in lines[firstAssistant...] { conn.emit(l) }
        await settle()
        #expect(rt.lastResult != nil)
        #expect(rt.unreviewed)

        // The JSONL now has those messages: rows with the same message.id remove the in-flight rows.
        let ids = rt.inFlight.map(\.id)
        let rows: [TranscriptRow] = [.prompt(uuid: nil, offset: 0)] + ids.enumerated().map { .assistantMessage(messageID: $1, offsets: [UInt64($0 + 1)]) }
        rt.reconcile(with: rows)
        #expect(rt.inFlight.isEmpty)
        #expect(rt.pendingPrompt == nil)

        // Late stream lines for a message already in the JSONL don't bring its in-flight row back.
        for l in lines[..<firstAssistant] { conn.emit(l) }
        await settle()
        #expect(rt.inFlight.isEmpty)
    }

    @Test func approvalRequestsShowAndAnswerOnce() async throws {
        let (rt, conn) = try await runtime()
        let lines = try String(contentsOf: Fixtures.streams.appending(path: "control-channel.jsonl"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        let candidates = lines.compactMap { l -> String? in
            guard let o = try? JSONDecoder().decode(JSONValue.self, from: Data(l.utf8)), o["direction"]?.stringValue == "in",
                  let lineValue = o["line"], let data = try? JSONEncoder().encode(lineValue) else { return nil }
            let line = String(decoding: data, as: UTF8.self)
            return line.contains("can_use_tool") ? line : nil
        }
        let request = try #require(candidates.first)
        conn.emit(request)
        await settle()
        let pending = try #require(rt.pendingRequests.first)
        #expect(rt.state == .awaitingApproval)
        await rt.respond(pending, .allow(pending))
        #expect(rt.pendingRequests.isEmpty)
        #expect(conn.written.last?.contains("\"behavior\":\"allow\"") == true)
    }
}
