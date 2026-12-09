import AppKit
import Foundation
import Layouts
import Testing
@testable import AppUI

/// Streaming text paced and fading in on the spring, run by Core Animation under a mask (ADR 0138).
@MainActor
struct ReplyFadeTests {
    @Test func theFadeLastsUntilTheSpringFirstReachesFullInk() {
        let fade = ReplyFade(spring: Theme.default.spring)
        // The default spring (ζ 0.8) first reaches its target in about a quarter second.
        #expect(fade.duration > 0.15 && fade.duration < 0.35)
    }

    /// The real cadence (11 characters every 35 ms): each chunk's groups start spread over the time until the
    /// next chunk, in order, and the text never trails by more than the lag.
    @Test func steadyChunksBecomeASteadyFlow() {
        let fade = ReplyFade(spring: Theme.default.spring)
        for k in 0..<40 { fade.grew(from: k * 11, to: (k + 1) * 11, at: Double(k) * 0.035) }
        let begins = fade.groups.map(\.begin)
        #expect(zip(begins.dropFirst(), begins).allSatisfy { $0 >= $1 })
        // Once the rate is measured, consecutive groups start ~3/350 s apart, not 11 characters at once.
        let gaps = zip(begins.dropFirst(), begins).map { $0 - $1 }.dropFirst(30)
        #expect(gaps.allSatisfy { $0 > 0.002 && $0 < 0.03 })
        #expect(begins.last! - 39 * 0.035 <= ReplyFade.maxLag + 0.04)
    }

    /// A burst lands at once: it's spread out over at most the lag.
    @Test func aBurstIsSpreadOut() {
        let fade = ReplyFade(spring: Theme.default.spring)
        fade.grew(from: 0, to: 200, at: 10)
        #expect(fade.groups.first?.begin == 10)
        let last = fade.groups.last!.begin
        #expect(last > 10.1 && last <= 10 + ReplyFade.maxLag)
        #expect(fade.end == last + fade.duration)
    }

    /// A huge burst gets bigger groups, not hundreds of mask layers.
    @Test func aHugeBurstIsCutIntoFewGroups() {
        let fade = ReplyFade(spring: Theme.default.spring)
        fade.grew(from: 0, to: 2000, at: 0)
        #expect(fade.groups.count == ReplyFade.maxGroupsPerChange)
        #expect(fade.range(of: fade.groups.count - 1, length: 2000).upperBound == 2000)
    }

    @Test func groupsCoverTheNewTextAndGoWhenDone() {
        let fade = ReplyFade(spring: Theme.default.spring)
        fade.grew(from: 0, to: 10, at: 0)
        #expect(fade.groups.map(\.location) == [0, 3, 6, 9])
        #expect(fade.range(of: 3, length: 10) == NSRange(location: 9, length: 1))
        #expect(fade.fadingStart(at: 0.01) == 0)
        #expect(fade.fadingStart(at: 5) == nil)
        #expect(fade.groups.isEmpty)
    }

    @Test func shrinkingDropsGroupsPastTheEnd() {
        let fade = ReplyFade(spring: Theme.default.spring)
        fade.grew(from: 0, to: 10, at: 0)
        fade.grew(from: 10, to: 20, at: 0.05)
        fade.grew(from: 20, to: 8, at: 0.06)  // Markdown ate characters (`**` became bold)
        #expect(fade.groups.map(\.location) == [0, 3, 6])
    }

    /// The JSONL row continues the in-flight row's text: it takes over the fade, so the end doesn't pop.
    @Test func handoffCarriesTheFadeToTheRowThatContinuesTheText() {
        ReplyFadeHandoff.reset()
        defer { ReplyFadeHandoff.reset() }
        let streaming = ReplyFade(spring: Theme.default.spring)
        streaming.grew(from: 0, to: 5, at: 10)
        let view = NSObject()
        ReplyFadeHandoff.note(ObjectIdentifier(view), text: NSAttributedString(string: "Hello"), fade: streaming, at: 10)
        #expect(ReplyFadeHandoff.take(continuing: NSAttributedString(string: "Other"), at: 10.1) == nil)
        let taken = try? #require(ReplyFadeHandoff.take(continuing: NSAttributedString(string: "Hello world"), at: 10.1))
        #expect(taken?.1 == 5)
        #expect(taken?.0 !== streaming)
        #expect(taken?.0.groups == streaming.groups)
        #expect(ReplyFadeHandoff.take(continuing: NSAttributedString(string: "Hello world"), at: 11) == nil)
    }
}
