import Foundation
import Testing
@testable import ReadModel

/// Side chats (ADR 0074): how their first message is recognised and what the app sends.
struct SideChatMarkerTests {
    @Test func theDesktopAppsReminderAndOursBothOpenASideChat() {
        let desktop = "<system-reminder>\n## The user forked this session from another session\n\nThe user forked this session at this point to ask something on the side; continue from here.\n</system-reminder>\n\n"
        #expect(SideChatMarker.opens(desktop))
        #expect(SideChatMarker.opens(SideChatMarker.reminder + "what is X?"))
    }

    @Test func thePhraseOutsideAReminderIsJustText() {
        #expect(!SideChatMarker.opens("I want to ask something on the side"))
        #expect(!SideChatMarker.opens("<system-reminder>Linked sessions now…</system-reminder> to ask something on the side"))
    }

    @Test func theOpeningLineShowsOnlyTheQuestion() throws {
        let line = #"{"type":"user","uuid":"u1","parentUuid":"p0","sessionId":"s","message":{"role":"user","content":[{"type":"text","text":"<system-reminder>\nforked to ask something on the side\n</system-reminder>"},{"type":"text","text":"what is X?"}]}}"#
        let url = FileManager.default.temporaryDirectory.appending(path: "side-\(UUID().uuidString).jsonl")
        try Data((line + "\n").utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let m = try #require(try TranscriptFileReader(fileURL: url).readMetadata().items.first)
        #expect(m.opensSideChat)
        #expect(m.parentUuid == "p0")
        #expect(m.promptText == "what is X?")
        #expect(SideChatMarker.openingOffset(in: url) == 0)
        #expect(SideChatMarker.offsets(of: ["u1", "nope"], in: url) == ["u1": 0])
    }

    @Test func titlesAndDisplayText() {
        #expect(SideChatMarker.title(for: "what should i never name?\nmore") == "btw: what should i never name?")
        #expect(SideChatMarker.title(for: String(repeating: "a", count: 100)).count == 5 + 80)
        #expect(SideChatMarker.display(SideChatMarker.reminder + "hi") == "hi")
        #expect(SideChatMarker.display("plain") == "plain")
    }
}
