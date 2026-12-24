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
        rt.publishInterval = .zero  // every delta at once: these tests are about reconciling, not pacing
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

    /// A message sent mid-turn waits below what Claude is still writing: that lands in the file first, so nothing jumps.
    @Test func aMessageSentMidTurnWaitsBelowTheReply() async throws {
        let (rt, conn) = try await runtime()
        func rows(_ rt: SessionRuntime) -> [String] {
            rt.liveRows(openRun: false).map { if case .prompt(let t, _, _) = $0 { t } else { "reply" } }
        }
        await rt.send("first", promptRows: 0)
        let lines = try String(contentsOf: Fixtures.streams.appending(path: "headless-turn.jsonl"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        let firstAssistant = try #require(lines.firstIndex { $0.contains("\"type\":\"assistant\"") })
        for l in lines[..<firstAssistant] { conn.emit(l) }
        await settle()
        #expect(rows(rt) == ["first", "reply"])  // it started the turn
        rt.reconcile(with: [.prompt(uuid: nil, offset: 0)])
        #expect(rows(rt) == ["reply"])

        await rt.send("second", promptRows: 1)
        #expect(rows(rt) == ["reply", "second"])
        let reply = try #require(rt.inFlight.first).id
        rt.reconcile(with: [.prompt(uuid: nil, offset: 0), .assistantMessage(messageID: reply, offsets: [1])])
        #expect(rows(rt) == ["second"])  // the reply's row took its place above
        rt.reconcile(with: [.prompt(uuid: nil, offset: 0), .assistantMessage(messageID: reply, offsets: [1]), .prompt(uuid: "q", offset: 2)])
        #expect(rows(rt).isEmpty)
    }

    /// The file can be ahead of the stream: a reply whose line was read first isn't shown a second time.
    @Test func aReplyReadFromTheFileFirstShowsOnce() async throws {
        let (rt, conn) = try await runtime()
        await rt.send("hi", promptRows: 0)
        let lines = try String(contentsOf: Fixtures.streams.appending(path: "headless-turn.jsonl"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        let ids = Set(lines.compactMap { l -> String? in
            guard l.contains("message_start"), let r = l.range(of: #""id":"msg[^"]*""#, options: .regularExpression) else { return nil }
            return String(l[r].dropFirst(6).dropLast())
        })
        try #require(!ids.isEmpty)
        rt.reconcile(with: [.prompt(uuid: nil, offset: 0)] + ids.map { .assistantMessage(messageID: $0, offsets: [1]) },
                     lines: Dictionary(uniqueKeysWithValues: ids.map { ($0, 99) }))
        for l in lines where !l.contains("\"type\":\"result\"") {
            conn.emit(l)
            await Task.yield()
            #expect(rt.liveRows(openRun: false).isEmpty)
        }
        await settle()
        #expect(rt.liveRows(openRun: false).isEmpty && rt.inFlight.isEmpty)
    }

    /// Several can wait at once: each goes when its own row is there. Those the turn didn't get become one prompt.
    @Test func messagesWaitingTogetherAllShow() async throws {
        let (rt, conn) = try await runtime()
        await rt.send("first", promptRows: 0)
        let lines = try String(contentsOf: Fixtures.streams.appending(path: "headless-turn.jsonl"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        for l in lines where !l.contains("\"type\":\"result\"") { conn.emit(l) }
        await settle()
        let start = TranscriptRow.prompt(uuid: nil, offset: 0)
        rt.reconcile(with: [start])
        for text in ["a", "b", "c"] { await rt.send(text, promptRows: 1) }
        #expect(rt.pendingPrompts.map(\.text) == ["a", "b", "c"])
        #expect(Set(rt.liveRows(openRun: false).map(\.id)).count == rt.liveRows(openRun: false).count)
        rt.reconcile(with: [start, .prompt(uuid: "a", offset: 1)])
        #expect(rt.pendingPrompts.map(\.text) == ["b", "c"])

        conn.emit(#"{"type":"result","subtype":"success","is_error":false,"result":"Done."}"#)
        await settle()
        #expect(rt.pendingPrompts.map(\.text) == ["b\nc"])
        rt.reconcile(with: [start, .prompt(uuid: "a", offset: 1), .prompt(uuid: "bc", offset: 2)])
        #expect(rt.pendingPrompts.isEmpty)
    }

    /// The CLI writes a reply's thinking line before its text line: the text keeps streaming in between, and the
    /// thinking stops showing here once its line is in the file.
    @Test func blocksHideAsTheirLinesLandAndTheMessageGoesWhenAllAre() async throws {
        let (rt, conn) = try await runtime()
        func ev(_ event: String) -> String {
            #"{"type":"stream_event","event":\#(event),"session_id":"s","parent_tool_use_id":null,"uuid":"\#(UUID().uuidString)","api_message_id":"msg_t"}"#
        }
        conn.emit(ev(#"{"type":"message_start","message":{"id":"msg_t","role":"assistant","content":[],"usage":{}}}"#))
        conn.emit(ev(#"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#))
        conn.emit(ev(#"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}"#))
        await settle()
        #expect(rt.inFlight.first?.shown.map(\.block.kind) == ["thinking"])

        // The thinking line lands (it joins a tool run, not a message row), then the stream says the block ended,
        // before the text block starts: every block so far is written, but the message isn't over.
        rt.reconcile(with: [.prompt(uuid: nil, offset: 0), .toolRun(steps: [], hasError: false)], lines: ["msg_t": 1])
        conn.emit(ev(#"{"type":"content_block_stop","index":0}"#))
        await settle()
        #expect(rt.inFlight.count == 1)

        // The text streams in: only the text shows.
        conn.emit(ev(#"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#))
        conn.emit(ev(#"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Hel"}}"#))
        conn.emit(ev(#"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"lo"}}"#))
        await settle()
        let m = try #require(rt.inFlight.first)
        #expect(m.shown.map(\.block.kind) == ["text"])
        #expect(m.shown.first?.block.text == "Hello")

        // The text line lands, then the stream says the block and the message ended: the message goes.
        let rows: [TranscriptRow] = [.prompt(uuid: nil, offset: 0), .toolRun(steps: [], hasError: false),
                                     .assistantMessage(messageID: "msg_t", offsets: [2])]
        rt.reconcile(with: rows, lines: ["msg_t": 2])
        #expect(rt.inFlight.first?.shown.isEmpty == true)
        conn.emit(ev(#"{"type":"content_block_stop","index":1}"#))
        await settle()
        #expect(rt.inFlight.first?.shown.isEmpty == true)
        conn.emit(ev(#"{"type":"message_stop"}"#))
        await settle()
        #expect(rt.inFlight.isEmpty)
    }

    /// A reply's text reaches the in-flight rows at most every `publishInterval` (ADR 0163): the first delta at once,
    /// the ones after it together, and any other change publishes what was held back first.
    @Test func textDeltasArePublishedAtMostEveryInterval() async throws {
        let (rt, conn) = try await runtime()
        rt.publishInterval = .seconds(600)  // never runs out here, however busy the machine is
        func ev(_ event: String) -> String {
            #"{"type":"stream_event","event":\#(event),"session_id":"s","parent_tool_use_id":null,"uuid":"\#(UUID().uuidString)","api_message_id":"msg_p"}"#
        }
        func delta(_ text: String) -> String {
            ev(#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"\#(text)"}}"#)
        }
        var text: String? { rt.inFlight.first?.blocks[0]?.text }
        conn.emit(ev(#"{"type":"message_start","message":{"id":"msg_p","role":"assistant","content":[],"usage":{}}}"#))
        conn.emit(ev(#"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#))
        conn.emit(delta("Hel"))
        await settle()
        #expect(text == "Hel")
        conn.emit(delta("lo"))
        conn.emit(delta(" there"))
        await settle()
        #expect(text == "Hel")
        // Held back, then an approval arrives: its reason, the text before it, is whole at once.
        conn.emit(delta("?"))
        conn.emit(try approvalRequest())
        await settle()
        #expect(text == "Hello there?")
        // Held back, then the block ends: its text goes out with it, without waiting.
        conn.emit(delta("!"))
        conn.emit(ev(#"{"type":"content_block_stop","index":0}"#))
        await settle()
        #expect(text == "Hello there?!")
        #expect(rt.inFlight.first?.blocks[0]?.stopped == true)
    }

    /// Text held back goes out by itself once the interval is over, with nothing else arriving.
    @Test func heldBackTextIsPublishedAfterTheInterval() async throws {
        let (rt, conn) = try await runtime()
        rt.publishInterval = .milliseconds(200)
        func ev(_ event: String) -> String {
            #"{"type":"stream_event","event":\#(event),"session_id":"s","parent_tool_use_id":null,"uuid":"\#(UUID().uuidString)","api_message_id":"msg_h"}"#
        }
        conn.emit(ev(#"{"type":"message_start","message":{"id":"msg_h","role":"assistant","content":[],"usage":{}}}"#))
        conn.emit(ev(#"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#))
        for text in ["Hel", "lo", " there"] {
            conn.emit(ev(#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"\#(text)"}}"#))
        }
        let deadline = ContinuousClock.now + .seconds(20)
        while rt.inFlight.first?.blocks[0]?.text != "Hello there", .now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(rt.inFlight.first?.blocks[0]?.text == "Hello there")
    }

    /// The first `can_use_tool` request in the control channel fixture, as the CLI writes it.
    private func approvalRequest() throws -> String {
        let lines = try String(contentsOf: Fixtures.streams.appending(path: "control-channel.jsonl"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        let candidates = lines.compactMap { l -> String? in
            guard let o = try? JSONDecoder().decode(JSONValue.self, from: Data(l.utf8)), o["direction"]?.stringValue == "in",
                  let lineValue = o["line"], let data = try? JSONEncoder().encode(lineValue) else { return nil }
            let line = String(decoding: data, as: UTF8.self)
            return line.contains("can_use_tool") ? line : nil
        }
        return try #require(candidates.first)
    }

    @Test func approvalRequestsShowAndAnswerOnce() async throws {
        let (rt, conn) = try await runtime()
        let request = try approvalRequest()
        conn.emit(request)
        await settle()
        let pending = try #require(rt.pendingRequests.first)
        #expect(rt.state == .awaitingApproval)
        await rt.respond(pending, .allow(pending))
        #expect(rt.pendingRequests.isEmpty)
        #expect(conn.written.last?.contains("\"behavior\":\"allow\"") == true)
    }

    /// Stopped while a reply streamed: the CLI never writes it, so its row goes once the turn has ended.
    @Test func aReplyCutOffByTheTurnsEndGoesAway() async throws {
        let (rt, conn) = try await runtime()
        rt.unwrittenGrace = .milliseconds(50)
        func ev(_ event: String) -> String {
            #"{"type":"stream_event","event":\#(event),"session_id":"s","parent_tool_use_id":null,"uuid":"\#(UUID().uuidString)","api_message_id":"msg_cut"}"#
        }
        conn.emit(ev(#"{"type":"message_start","message":{"id":"msg_cut","role":"assistant","content":[],"usage":{}}}"#))
        conn.emit(ev(#"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#))
        await settle()
        #expect(rt.inFlight.count == 1)
        conn.emit(#"{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"s","duration_ms":1,"num_turns":1}"#)
        await settle()
        try await Task.sleep(for: .milliseconds(120))
        #expect(rt.inFlight.isEmpty)
        // Late stream events for it don't bring it back.
        conn.emit(ev(#"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"x"}}"#))
        await settle()
        #expect(rt.inFlight.isEmpty)
    }
}
