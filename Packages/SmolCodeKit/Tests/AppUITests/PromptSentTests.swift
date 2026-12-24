import Foundation
import ReadModel
import AppCore
import Testing
@testable import AppUI

/// Sending the next message ends the turn before it at once, not when the message's line is in the file: the Next step
/// card left late, and the files of the last reply went and came back.
@MainActor
struct PromptSentTests {
    private let edit = #"{"type":"assistant","uuid":"a1","parentUuid":"u1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Edit","input":{"file_path":"/r/a.js","old_string":"a","new_string":"b"}}]}}"#
    private let step = #"{"type":"assistant","uuid":"a2","parentUuid":"r1","message":{"id":"m2","role":"assistant","content":[{"type":"tool_use","id":"t2","name":"\#(AppToolNames.wrapUp)","input":{"recap":"Edited a.js.","ask":"Run the tests?","actions":[{"label":"Run them"}]}}]}}"#
    private func result(_ uuid: String, _ call: String, _ text: String) -> String {
        #"{"type":"user","uuid":"\#(uuid)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(call)","content":"\#(text)"}]}}"#
    }
    private func prompt(_ uuid: String, _ text: String) -> String { #"{"type":"user","uuid":"\#(uuid)","message":{"role":"user","content":"\#(text)"}}"# }

    @Test func theTurnBeforeIsOverOnceAPromptIsSent() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "sent-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        var lines = [prompt("u1", "Edit it"), edit, result("r1", "t1", "ok"), step, result("r2", "t2", "Shown in the Next step card."),
                     #"{"type":"assistant","uuid":"a3","message":{"id":"m3","role":"assistant","content":[{"type":"text","text":"Edited."}]}}"#]
        func write() throws { try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: false, encoding: .utf8) }
        try write()
        let t = TranscriptModel(sessionID: SessionID("s"), fileURL: url)
        await t.refresh()
        func files() -> [String] { t.rows.flatMap { t.turnChanges(for: $0) }.map(\.path) }
        try #require(t.shownNextStep != nil)
        #expect(files() == ["/r/a.js"])
        let before = t.rows.count

        t.notePromptSent()
        #expect(t.shownNextStep == nil && t.rows.count == before)  // collapsed in its place, not gone
        #expect(files() == ["/r/a.js"])
        t.turnLive = true  // the process reports the turn before the prompt's line is read
        #expect(files() == ["/r/a.js"] && t.promptSent)
        let shown = t.rows

        lines.append(prompt("u2", "Now the tests"))
        try write()
        await t.refresh()
        #expect(!t.promptSent && Array(t.rows.dropLast()) == shown)  // only the prompt is new
        #expect(files() == ["/r/a.js"])
    }

    @Test func aPromptThatCouldNotBeSentBringsTheCardBack() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "sent-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try ([prompt("u1", "Edit it"), step, result("r2", "t2", "Shown in the Next step card.")].joined(separator: "\n") + "\n")
            .write(to: url, atomically: true, encoding: .utf8)
        let t = TranscriptModel(sessionID: SessionID("s"), fileURL: url)
        await t.refresh()
        t.notePromptSent()
        #expect(t.shownNextStep == nil)
        t.notePromptSent(false)
        #expect(t.shownNextStep != nil)
    }
}
