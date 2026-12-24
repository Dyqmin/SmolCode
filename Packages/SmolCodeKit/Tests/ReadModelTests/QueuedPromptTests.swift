import AppCore
import Foundation
import Testing
@testable import ReadModel

/// Messages sent while a turn runs: the CLI writes them as `queued_command` attachments (cli-facts).
struct QueuedPromptTests {
    private func attachment(_ uuid: String, parent: String, _ prompt: String, mode: String = "prompt", more: String = "") -> String {
        #"{"parentUuid":"\#(parent)","isSidechain":false,"attachment":{"type":"queued_command","prompt":\#(prompt),"commandMode":"\#(mode)"\#(more)},"type":"attachment","uuid":"\#(uuid)","timestamp":"2026-12-24T10:00:05.000Z"}"#
    }

    private func write(_ lines: [String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "queued-\(UUID().uuidString).jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private let start = [
        #"{"type":"user","uuid":"u1","parentUuid":null,"message":{"role":"user","content":"Design it"}}"#,
        #"{"type":"assistant","uuid":"a1","parentUuid":"u1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{}}]}}"#,
        #"{"type":"assistant","uuid":"a2","parentUuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t2","name":"Bash","input":{}}]}}"#,
        #"{"type":"user","uuid":"r1","parentUuid":"a1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}"#,
        #"{"type":"user","uuid":"r2","parentUuid":"a2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t2","content":"ok"}]}}"#,
    ]
    private let reply = #"{"type":"assistant","uuid":"a3","parentUuid":"q1","message":{"id":"m2","role":"assistant","content":[{"type":"text","text":"JavaScript."}]}}"#

    @Test func itSitsWhereClaudeGotIt() throws {
        // Its parent is an earlier result than the last line, which must not look like a rewind.
        let url = try write(start + [attachment("q1", parent: "r1", #""Which language?""#), reply])
        defer { try? FileManager.default.removeItem(at: url) }
        var b = TranscriptOutlineBuilder()
        let reader = TranscriptFileReader(fileURL: url)
        try reader.extendOutline(&b)
        try #require(b.rows.count == 4)
        guard case .prompt = b.rows[0], case .toolRun(let steps, _) = b.rows[1], case .prompt(let uuid, let offset) = b.rows[2],
              case .assistantMessage = b.rows[3] else { Issue.record("\(b.rows)"); return }
        #expect(steps.count == 2 && uuid == "q1")
        guard case .userPrompt(_, let text)? = try reader.entry(at: offset) else { Issue.record("not a prompt"); return }
        #expect(text == "Which language?")
    }

    @Test func aLongOneAndItsImagesAreRead() throws {
        let pixel = Data([1, 2, 3]).base64EncodedString()
        let long = String(repeating: "word ", count: 600)
        let blocks = #"[{"type":"text","text":"\#(long)"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(pixel)"}}]"#
        let url = try write(start + [attachment("q1", parent: "r2", blocks, more: #","origin":{"kind":"human"}"#), reply])
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = TranscriptFileReader(fileURL: url)
        let m = try #require(try reader.readMetadata().items.first { $0.uuid == "q1" })
        #expect(m.isRealPrompt && m.imageCount == 1 && m.promptText?.hasPrefix("word word") == true)
        #expect(PromptImages.read(reader, at: m.offset).map(\.data) == [Data([1, 2, 3])])
    }

    /// A fork made in the middle of a turn (ADR 0211): the CLI closes the cut turn with a reply of its own.
    @Test func theCLIsFillerReplyHasNoRow() throws {
        func reply(_ uuid: String, _ model: String) -> String {
            #"{"type":"assistant","uuid":"\#(uuid)","parentUuid":"r2","message":{"id":"\#(uuid)","model":"\#(model)","role":"assistant","content":[{"type":"text","text":"No response requested."}]}}"#
        }
        let url = try write(start + [reply("f1", "<synthetic>"), reply("f2", "claude-sonnet-5-6")])
        defer { try? FileManager.default.removeItem(at: url) }
        var b = TranscriptOutlineBuilder()
        try TranscriptFileReader(fileURL: url).extendOutline(&b)
        #expect(b.rows.count == 3)  // the prompt, the tools, and the reply a model wrote
        guard case .assistantMessage("f2", _)? = b.rows.last else { Issue.record("\(b.rows)"); return }
    }

    @Test func whatTheUserDidNotWriteStaysOut() throws {
        let url = try write(start + [
            attachment("q1", parent: "r2", #""<task-notification>done</task-notification>""#, mode: "task-notification"),
            attachment("q2", parent: "q1", #""<agent-message from=\"x\">hi</agent-message>""#, more: #","isMeta":true,"origin":{"kind":"peer"}"#),
            #"{"parentUuid":"q2","isSidechain":false,"attachment":{"type":"environment","text":"queued_command"},"type":"attachment","uuid":"e1"}"#,
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try TranscriptFileReader(fileURL: url).readMetadata().items.filter(\.isRealPrompt).map(\.uuid) == ["u1"])
    }
}
