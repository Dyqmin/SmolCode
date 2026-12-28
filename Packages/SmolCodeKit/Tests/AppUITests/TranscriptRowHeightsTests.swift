import AppCore
import Foundation
import Layouts
import ReadModel
import Testing
@testable import AppUI

/// The heights the transcript's table goes by, without a table.
@MainActor
struct TranscriptRowHeightsTests {
    private func heights(replies: Int = 1) async throws -> (TranscriptRowHeights, TranscriptRowBuilder, [TranscriptRow]) {
        var lines = "", parent: Any = NSNull()
        for i in 0..<replies {
            for (type, uuid) in [("user", "u\(i)"), ("assistant", "a\(i)")] {
                let text = String(repeating: "Words that wrap onto more lines in a narrow column. ", count: type == "user" ? 1 : 8)
                let message: [String: Any] = type == "user" ? ["role": "user", "content": text]
                    : ["id": "msg_\(uuid)", "role": "assistant", "content": [["type": "text", "text": text]]]
                let object: [String: Any] = ["parentUuid": parent, "isSidechain": false, "type": type, "uuid": uuid,
                                             "timestamp": "2026-12-15T09:00:00.000Z", "sessionId": "s", "message": message]
                lines += String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) + "\n"
                parent = uuid
            }
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "heights-\(UUID().uuidString).jsonl")
        try lines.write(to: url, atomically: true, encoding: .utf8)
        let model = TranscriptModel(sessionID: SessionID("heights"), fileURL: url)
        await model.refresh()
        let builder = TranscriptRowBuilder(transcript: model)
        return (TranscriptRowHeights(builder: builder), builder, model.rows)
    }

    @Test func anotherWidthMakesHeightsStale() async throws {
        let (heights, _, rows) = try await heights()
        let reply = try #require(rows.last), k = heights.key(reply)
        heights.invalidate(width: 700)
        let wide = heights.measure(reply, k, at: 700)
        #expect(heights.measuredHeight(k) == wide && heights.staleHeight(k) == nil)

        heights.invalidate(width: 400)
        #expect(heights.width == 400)
        #expect(heights.measuredHeight(k) == nil && heights.staleHeight(k) == wide)
        // From its text and the overhead found at the first width: the same as a view measured at this one.
        let narrow = heights.measure(reply, k, at: 400)
        #expect(narrow > wide && heights.staleHeight(k) == nil)
        heights.removeAll()
        #expect(heights.measure(reply, k, at: 400) == narrow)
    }

    /// A step of a live resize measures replies from their text alone, and leaves the other rows to the table's question.
    @Test func aResizeStepMeasuresOnlyText() async throws {
        let (heights, _, rows) = try await heights()
        let prompt = rows[0], reply = rows[1]
        for row in rows { heights.measure(row, heights.key(row), at: 700) }
        for row in rows { heights.measureTextOrForget(row, at: 400) }
        #expect(heights.measuredHeight(heights.key(prompt)) == nil)
        let stepped = heights.measuredHeight(heights.key(reply))
        #expect(stepped != nil && stepped == heights.measure(reply, heights.key(reply), at: 400))
    }

    @Test func nothingHoldsWithAnotherTheme() async throws {
        let (heights, _, rows) = try await heights()
        let k = heights.key(rows[1])
        heights.measure(rows[1], k, at: 700)
        heights.invalidate(width: 400)
        heights.measure(rows[1], k, at: 400)
        heights.removeAll()
        #expect(heights.measuredHeight(k) == nil && heights.staleHeight(k) == nil)
    }

    /// What a row shows is part of its key, so a height never stands for other content.
    @Test func theKeyTellsWhatTheRowShows() async throws {
        let (heights, builder, rows) = try await heights(replies: 2)
        let last = try #require(rows.last), k = heights.key(last)
        builder.tailHasMessage = true
        #expect(heights.key(last) != k, "its bar is hidden while a reply streams in")
        #expect(heights.key(rows[1]) == heights.key(rows[1]))
        builder.tailHasMessage = false
        #expect(heights.key(last) == k)
        builder.transcript.expanded.insert(last.id)
        #expect(heights.key(last) != k)
    }

    @Test func heightsAreDroppedOnceThereAreFarMoreThanRows() async throws {
        let (heights, builder, rows) = try await heights()
        let k = heights.key(rows[1])
        heights.measure(rows[1], k, at: 700)
        heights.trim(rowCount: rows.count)
        #expect(heights.measuredHeight(k) != nil)
        // The same row with ever other steps open: 200 heights is the least it keeps.
        for step in 0..<200 {
            builder.transcript.toggledSteps[rows[1].id] = [step]
            heights.measure(rows[1], heights.key(rows[1]), at: 700)
        }
        heights.trim(rowCount: rows.count)
        #expect(heights.measuredHeight(k) == nil)
    }
}
