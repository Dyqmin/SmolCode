import Foundation
import ReadModel
import Testing
@testable import AppUI

struct CacheClockTests {
    /// What the timer and the Cache ring show at a moment.
    private func shown(_ w: CacheWarmth, at date: Date, countdown: Bool) -> String {
        let left = CacheClock.left(w, now: date)
        let minutes = Int((left / 60).rounded(.up))  // the Cache ring's help
        let text = countdown ? CacheClock.short(left, known: true) + CacheClock.label(left, known: true) : "\(minutes)"
        return "\(w.remaining(at: date)) \(text)"
    }

    /// Between two entries nothing shown changes: no update is missed, none is late (beyond the 1 ms each entry
    /// waits past its boundary).
    @Test(arguments: [CacheTTL.fiveMinutes, .oneHour], [true, false])
    func redrawsExactlyWhenSomethingShownChanges(ttl: CacheTTL, countdown: Bool) {
        let start = Date(timeIntervalSince1970: 1_000_000.25)
        let w = CacheWarmth(ttl: ttl, lastResponse: start.addingTimeInterval(-3.4))
        let entries = CacheClock.Schedule(warmth: w, countdown: countdown).entries(from: start, mode: .normal)
        #expect(entries.last == .distantFuture)
        #expect(entries.first == start)
        let end = w.lastResponse.addingTimeInterval(w.ttlSeconds)
        var t = start
        while t < end.addingTimeInterval(5) {
            let entry = entries.last { $0 <= t.addingTimeInterval(0.002) }!
            #expect(shown(w, at: t, countdown: countdown) == shown(w, at: entry, countdown: countdown), "at \(t.timeIntervalSince(start))")
            t.addTimeInterval(0.1)
        }
        // Far fewer than one a second.
        #expect(entries.count < (ttl == .oneHour ? 140 : 80))
    }

    @Test func coldOrUnknownIsOneEntry() {
        let now = Date()
        #expect(CacheClock.Schedule(warmth: nil).entries(from: now, mode: .normal) == [now])
        let cold = CacheWarmth(ttl: .fiveMinutes, lastResponse: now.addingTimeInterval(-400))
        #expect(CacheClock.Schedule(warmth: cold).entries(from: now, mode: .normal) == [now])
    }
}
