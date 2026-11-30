import AppCore
import Foundation
import Testing
@testable import AppUI

struct AttentionSoundTests {
    let a = SessionID("a"), b = SessionID("b")

    @Test func launchRecordsWithoutPlaying() {
        var t = AttentionSoundTracker()
        #expect(t.update(needing: [a], done: [b], looking: nil) == nil)
        #expect(t.update(needing: [a], done: [b], looking: nil) == nil)
    }

    @Test func newStatesPlayOnceAndNeedsYouWins() {
        var t = AttentionSoundTracker()
        _ = t.update(needing: [], done: [], looking: nil)
        #expect(t.update(needing: [], done: [a], looking: nil) == .finished)
        #expect(t.update(needing: [], done: [a], looking: nil) == nil)
        #expect(t.update(needing: [b], done: [a, b], looking: nil) == .needsYou)
    }

    @Test func theSessionYouAreLookingAtStaysQuiet() {
        var t = AttentionSoundTracker()
        _ = t.update(needing: [], done: [], looking: a)
        #expect(t.update(needing: [a], done: [], looking: a) == nil)
        #expect(t.update(needing: [a, b], done: [], looking: a) == .needsYou)
    }

    @Test func pulsesOnlyForWaitingStatesFastestForNeedsYou() throws {
        #expect(AttentionPulse(.idle) == nil && AttentionPulse(.doneUnreviewed) == nil)
        let fast = try #require(AttentionPulse(.needsYou)), slow = try #require(AttentionPulse(.working))
        #expect(fast.period < slow.period)
        let samples = stride(from: 0.0, to: slow.period, by: 0.05).map { slow.opacity(at: Date(timeIntervalSinceReferenceDate: $0)) }
        #expect(samples.allSatisfy { $0 >= slow.minOpacity - 1e-9 && $0 <= 1 + 1e-9 })
    }

    @Test func soundChoicesRoundTripThroughTheirStoredString() {
        for c in [SoundChoice.none, .system("Glass"), .file("/Users/me/Sounds/ding.mp3")] {
            #expect(SoundChoice(stored: c.stored) == c)
        }
        #expect(SoundChoice(stored: "bogus") == .none)
        #expect(SoundChoice.file("/a/b/ding.mp3").title == "ding.mp3")
        #expect(SoundChoice.systemNames.contains("Glass"))
        #expect(SoundChoice.file("/nonexistent/x.mp3").makeSound() == nil)
    }
}

struct AttentionSoundDefaultsTests {
    @Test func noSoundUntilOneIsChosen() {
        for s in AttentionSound.allCases { #expect(s.defaultChoice == .none) }
    }
}
