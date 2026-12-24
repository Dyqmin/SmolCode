import AppCore
import Foundation
import Testing
@testable import ReadModel

// Nested Sessions in the transcript (ADR 0205): the brief, the notes, and the call's own row.

private func outline(_ lines: [String]) throws -> [TranscriptRow] {
    let url = FileManager.default.temporaryDirectory.appending(path: "nested-\(UUID().uuidString).jsonl")
    try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: url) }
    var builder = TranscriptOutlineBuilder()
    for m in try TranscriptFileReader(fileURL: url).readMetadata().items { builder.append(m) }
    return builder.rows
}

private func user(_ text: String, uuid: String) throws -> String {
    let content = String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
    return #"{"type":"user","uuid":"\#(uuid)","message":{"role":"user","content":\#(content)}}"#
}

@Test func aBriefReadsBackAsWritten() throws {
    let brief = NestedBrief(background: "The parser is new.\n\nKeep its API.", task: "Fix `parse()`.\n\nTask: done when tests pass.")
    #expect(NestedBrief(brief.text) == brief)
    #expect(NestedBrief("Task:\nFix it") == nil)
    let fork = NestedBrief(background: "", task: "Fix it.\n\nTask: all of it.")  // ADR 0211
    #expect(fork.text.hasPrefix("Task (from the session that started this one):\n"))  // the desktop app's, so its forks read too
    #expect(NestedBrief(fork.text) == fork && !fork.text.contains("Background"))
    #expect(NestedBrief("Background (from the session that started this one):\nonly that") == nil)
}

@Test func aNoteIsAnEventNotAPrompt() throws {
    let note = NestedSessions.note(summary: "Message from nested session Docs", body: "Done. </nested-sessions-event> more")
    let rows = try outline([user("Do it", uuid: "a"), user(note, uuid: "b")])
    #expect(rows.count == 2)
    #expect(rows.filter(\.isPromptLike).count == 1)
    guard case .toolRun(let steps, _) = rows[1] else { Issue.record("\(rows[1])"); return }
    #expect(steps[0].name == "Nested Session")
    #expect(CLIEvent(note, originKind: nil).summary == "Message from nested session Docs")
    #expect(note.components(separatedBy: "</nested-sessions-event>").count == 2)  // a child's words can't close it
}

@Test func aNoteInFrontOfAMessageDoesNotShow() throws {
    let text = NestedSessions.reminder("It said </system-reminder> once.") + "Thanks, go on"
    #expect(SystemReminders.strip(text) == "Thanks, go on")
}

@Test func aStartSessionCallHasItsOwnRow() throws {
    let name = AppToolNames.startSession
    let rows = try outline([
        user("Make a session for the docs", uuid: "a"),
        #"{"type":"assistant","uuid":"b","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"r1","name":"Read","input":{}}]}}"#,
        #"{"type":"assistant","uuid":"c","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"\#(name)","input":{"title":"Docs"}}]}}"#,
        #"{"type":"user","uuid":"d","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"Started"}]}}"#,
    ])
    #expect(rows.count == 3)
    guard case .nestedSession(let step) = rows[2] else { Issue.record("\(rows[2])"); return }
    #expect(step.toolUseID == "t1")
    #expect(step.resultOffset != nil)
}

@Test func aMessageToANestedSessionReadsBack() {
    let m = NestedMessage(from: "Fix the \u{201C}parser\u{201D}", body: "Keep `parse()`.\n\nThen stop.")
    #expect(NestedMessage(m.text) == m)
    #expect(NestedMessage("Message to the team") == nil && NestedBrief(m.text) == nil && !NestedSessions.isNote(m.text))
}

@Test func aNotesRowCountsSessionsAndLeavesTheTagsOut() {
    #expect(NestedSessions.summary(["Docs"]) == "Message from nested Session Docs")
    #expect(NestedSessions.summary(["Docs", "Docs"]) == "2 messages from nested Session Docs")
    #expect(NestedSessions.summary(["Docs", "Tests", "Docs"]) == "Messages from 2 nested Sessions")
    #expect(NestedSessions.body(NestedSessions.note(summary: "S", body: "Done.\n\nAll of it.")) == "Done.\n\nAll of it.")
    #expect(NestedSessions.body("<task-notification>x") == "<task-notification>x")
}
