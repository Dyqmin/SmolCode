import Foundation
import Testing
@testable import ReadModel

struct TextShapeTests {
    @Test func linesWrapAtTheWidthAsked() {
        let text = TextShape(String(repeating: "a", count: 100) + "\nshort\n\n")
        #expect(text.empty == 2)
        #expect(text.lines(at: 25) == 5 && text.lines(at: 40) == 4 && text.lines(at: 60) == 3 && text.lines(at: 105) == 2)
        #expect(text.lines(at: 1_000) == 2)
        #expect((3.0...4.0).contains(text.lines(at: 50)))
        #expect(text.lines(at: 12.5) == 10)
        #expect(TextShape("") == TextShape() && TextShape().lines(at: 60) == 0)
    }

    @Test func wideCharactersCountTwice() {
        #expect(TextShape(String(repeating: "滚", count: 30)).lines(at: 60) == 1 && TextShape(String(repeating: "滚", count: 31)).lines(at: 60) == 2)
        #expect(TextShape(String(repeating: "ż", count: 60)).lines(at: 60) == 1)
    }

    @Test func cardsShowOnlyTheirFirstLines() {
        let long = (0..<400).map(String.init).joined(separator: "\n")
        let attached = RowShape(prompt: PromptQuotes.prompt("Why?", quotes: [.init(kind: .attach, text: long)]))
        #expect(attached.cards == 1 && attached.cardLines == 6 && attached.text.lines(at: 60) == 1)
        let commented = RowShape(prompt: PromptComments.prompt("Fix it.", commenting: [.init(path: "a", line: 1, language: "", code: long, text: "Hm")]))
        #expect(commented.cards == 1 && commented.cardLines == 3 && commented.text.lines(at: 60) == 2)
        #expect(RowShape(prompt: "<b>not a marker</b>").text.lines(at: 60) == 1)
    }

    /// Decoding hands on a reply's text and not its thinking's, which no row's height is estimated from.
    @Test func onlyAReplysTextIsCounted() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "shape-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data((#"{"type":"assistant","uuid":"a","sessionId":"s","timestamp":"2026-12-28T09:00:00.000Z","message":{"id":"m","role":"assistant","content":[{"type":"thinking","thinking":"a\nb\nc"},{"type":"text","text":"one\ntwo"}]}}"# + "\n").utf8).write(to: url)
        let reply = try #require(try TranscriptFileReader(fileURL: url).readMetadata().items.first)
        #expect(reply.blocks.map(\.text) == [nil, "one\ntwo"])
        var outline = TranscriptOutlineBuilder()
        outline.append(reply)
        #expect(outline.shapes[reply.offset]?.text.lines(at: 60) == 2)
    }
}
