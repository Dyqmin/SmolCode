import AppCore
import Foundation
import ReadModel
import Testing
@testable import AppUI

/// How far a row's estimated height is from the one it gets once shown (ADR 0189), row by row: over a whole document, too tall
/// and too short would cancel out.
@MainActor
struct RowEstimateTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let name: String, type: String, text: String
        var testDescription: String { name }
    }

    nonisolated static let log = (0..<400).map { "2026-12-28 10:00:\($0) request \($0) finished" + String(repeating: ", retried", count: $0 % 7) }
    nonisolated static let paragraph = "A paragraph of a reply that is long enough to wrap onto a second line in the readable column of the transcript, as most do."

    nonisolated static let cases: [Case] = [
        Case(name: "a short prompt", type: "user", text: "Run the tests"),
        Case(name: "a pasted log", type: "user", text: log.joined(separator: "\n")),
        Case(name: "a pasted log with empty lines", type: "user", text: log.joined(separator: "\n\n\n")),
        Case(name: "attached code", type: "user", text: PromptQuotes.prompt("What is this?", quotes: [
            .init(kind: .attach, text: log.joined(separator: "\n"), source: "/code/app/server.log:L1-L400")])),
        Case(name: "a short attachment", type: "user", text: PromptQuotes.prompt("And this?", quotes: [.init(kind: .attach, text: "let a = 1")])),
        Case(name: "a quoted reply", type: "user", text: PromptQuotes.prompt("Why?", quoting: [paragraph], kind: .reply)),
        Case(name: "code comments", type: "user", text: PromptComments.prompt("Fix both.", commenting: [
            .init(path: "a.swift", line: 1, lastLine: 400, language: "swift", code: log.joined(separator: "\n"), text: "Too long"),
            .init(path: "b.swift", line: 9, language: "swift", code: "let a = 1", text: "Name it")])),
        Case(name: "a shell run", type: "user", text: ShellBlocks.prompt("See?", after: [ShellRun(command: "cat log", stdout: log.joined(separator: "\n"))])),
        Case(name: "code between texts", type: "user", text: (0..<30).map { "Step \($0):\n\n```swift\nlet a = \($0)\n\nprint(a)\n```\n\n" }.joined()),
        Case(name: "one long code block", type: "user", text: "Look:\n```\n" + log.joined(separator: "\n") + "\n```"),
        Case(name: "Chinese", type: "user", text: String(repeating: "滚动条在长对话中跳动，因为行高是估计的。", count: 60)),
        Case(name: "Polish", type: "user", text: String(repeating: "Zażółć gęślą jaźń, a potem przewiń długą sesję do góry. ", count: 60)),
        Case(name: "emoji", type: "user", text: String(repeating: "🙂 ", count: 400)),
        Case(name: "a short reply", type: "assistant", text: "Done."),
        Case(name: "paragraphs", type: "assistant", text: Array(repeating: paragraph, count: 40).joined(separator: "\n\n")),
        Case(name: "a list", type: "assistant", text: (0..<60).map { "- item \($0) with a few words" }.joined(separator: "\n")),
    ]

    @Test(arguments: cases, [CGFloat(900), 600, 450])
    func aRowIsEstimatedNearItsHeight(_ c: Case, width: CGFloat) async throws {
        let message: [String: Any] = c.type == "user" ? ["role": "user", "content": c.text]
            : ["id": "m", "role": "assistant", "content": [["type": "text", "text": c.text]]]
        let object: [String: Any] = ["parentUuid": NSNull(), "isSidechain": false, "type": c.type, "uuid": "u", "sessionId": "s",
                                     "timestamp": "2026-12-28T09:00:00.000Z", "message": message]
        let url = FileManager.default.temporaryDirectory.appending(path: "estimate-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try (JSONSerialization.data(withJSONObject: object) + Data("\n".utf8)).write(to: url)
        let model = TranscriptModel(sessionID: SessionID("s"), fileURL: url)
        await model.refresh()
        let heights = TranscriptTable.Coordinator(transcript: model).heights, row = try #require(model.rows.first)
        let column = heights.layoutWidth(column: width)
        let estimated = heights.estimate(row, at: column), real = heights.measure(row, heights.key(row), at: column)
        #expect(abs(estimated - real) <= max(60, real * 0.2), "estimated \(estimated) pt, is \(real) pt")
    }
}
