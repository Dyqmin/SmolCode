import AppKit
import Testing
@testable import AppUI

extension TranscriptRowsAhead {
    /// A frame of the display with `left` seconds to go, up to where it's committed. A window never shown has no clock.
    func frame(left: Double = 1 / 120) async {
        frameBegan(until: now() + left)
        await withCheckedContinuation { committed in
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 2_200_000) { _, _ in committed.resume() }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }
}

/// When rows are measured ahead of a scroll, with a clock of the test's own.
@MainActor
struct TranscriptRowsAheadTests {
    /// Rows that take 3 ms each to measure.
    @MainActor
    private final class Rows {
        let ahead = TranscriptRowsAhead(), view = NSView()
        var time = 100.0, count = 0, told: [IndexSet] = []

        init() {
            ahead.view = view
            ahead.now = { [unowned self] in time }
            ahead.next = { [unowned self] _ in count }
            ahead.measure = { [unowned self] _ in count += 1; time += 0.003 }
            ahead.measured = { [unowned self] in told.append($0) }
        }
    }

    @Test func aFrameWithoutTimeForARowMeasuresNone() async {
        let rows = Rows()
        rows.ahead.scrolled()
        await rows.ahead.frame(left: TranscriptRowsAhead.rowTime - 0.001)
        #expect(rows.count == 0 && rows.told.isEmpty)
        rows.ahead.scrolled()
        await rows.ahead.frame(left: -0.02)  // a long frame, its tick late
        #expect(rows.count == 0 && rows.told.isEmpty)
    }

    /// A 60 Hz frame has time for more than one row. The table moves what's on screen back in place each time it's told.
    @Test func aFrameWithTimeForSeveralRowsTellsTheTableOnce() async {
        let rows = Rows()
        rows.ahead.scrolled()
        await rows.ahead.frame(left: 0.0145)
        #expect(rows.told == [IndexSet(0..<4)])  // the last one started with 5.5 ms left
    }

    @Test func nothingRunsOnceScrollingStopped() async throws {
        let rows = Rows()
        var rests = 0
        rows.ahead.rested = { rests += 1 }
        #expect(rows.ahead.link == nil)
        rows.ahead.scrolled()
        let link = try #require(rows.ahead.link)
        #expect(!link.isPaused)
        await rows.ahead.frame()
        #expect(!link.isPaused && rows.count == 2)
        await rows.ahead.frame()  // a slow scroll leaves frames out
        #expect(!link.isPaused && rows.count == 2 && rests == 0)
        rows.time += TranscriptRowsAhead.rest
        await rows.ahead.frame()
        #expect(link.isPaused && rows.count == 2 && rests == 1)
        rows.ahead.scrolled()
        #expect(!link.isPaused && rows.ahead.link === link)
    }

    /// The run loop keeps the link and the link its target: closed in the middle of a scroll, a transcript must not be kept by them.
    @Test func theClockGoesWithTheTranscript() async throws {
        weak var ahead: TranscriptRowsAhead?
        weak var link: CADisplayLink?
        try autoreleasepool {
            let rows = Rows()
            rows.ahead.scrolled()
            ahead = rows.ahead
            link = try #require(rows.ahead.link)
        }
        #expect(ahead == nil && link == nil)
    }
}
