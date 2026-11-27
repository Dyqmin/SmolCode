import Foundation
import TestFixtures
import Testing
@testable import ReadModel

private let manifest = Fixtures.manifest
private func url(_ scenario: String, _ cwd: String) -> URL {
    Fixtures.transcript(cwd: manifest.cwds[cwd]!, session: manifest.sessions[scenario]!)
}

struct CatchUpTests {
    @Test func wholeSessionCard() throws {
        let card = try TranscriptFileReader(fileURL: url("basic", "repoA")).catchUp(from: 0)
        #expect(!card.isEmpty)
        #expect(!card.filesChanged.isEmpty)
        #expect(card.lastMessage != nil)
        #expect(card.prompts >= 1)
        #expect(card.endOffset == UInt64(try Data(contentsOf: url("basic", "repoA")).count))
    }

    @Test func failingCommandsArePassFail() throws {
        let card = try TranscriptFileReader(fileURL: url("errors", "repoB")).catchUp(from: 0)
        #expect(card.commands.contains { $0.passed == false })
        #expect(card.failedCommands >= 1)
    }

    @Test func deterministic() throws {
        for (s, c) in [("basic", "repoA"), ("errors", "repoB"), ("mixed", "repoB"), ("compaction", "repoA")] {
            let reader = TranscriptFileReader(fileURL: url(s, c))
            #expect(try reader.catchUp(from: 0) == reader.catchUp(from: 0))
        }
    }

    @Test func emptyWhenNothingIsNew() throws {
        let u = url("basic", "repoA")
        let size = UInt64(try Data(contentsOf: u).count)
        #expect(try TranscriptFileReader(fileURL: u).catchUp(from: size).isEmpty)
    }

    @Test func onlyTheRangeCounts() throws {
        let reader = TranscriptFileReader(fileURL: url("basic", "repoA"))
        let meta = try reader.readMetadata().items
        let lastPrompt = try #require(meta.last { $0.isRealPrompt })
        let tail = try reader.catchUp(from: lastPrompt.offset)
        let whole = try reader.catchUp(from: 0)
        #expect(tail.prompts <= whole.prompts)
        #expect(tail.filesChanged.count <= whole.filesChanged.count)
    }

    @Test func questionDetection() {
        var c = CatchUp()
        c.lastMessage = "Should I also update the docs?"
        #expect(c.endsWithQuestion)
        c.lastMessage = "Done."
        #expect(!c.endsWithQuestion)
    }
}
