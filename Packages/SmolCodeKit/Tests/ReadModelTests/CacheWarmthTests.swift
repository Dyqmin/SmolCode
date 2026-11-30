import Foundation
import Testing
@testable import ReadModel

struct CacheWarmthTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func remainingStepsDownInTwelfthsAndEndsCold() {
        let w = CacheWarmth(ttl: .fiveMinutes, lastResponse: t0)
        #expect(w.remaining(at: t0) == 1)
        // 1 s in: still the top step (rounded up), so the ring doesn't move every second.
        #expect(w.remaining(at: t0 + 1) == 1)
        #expect(w.remaining(at: t0 + 150) == 0.5)
        #expect(w.remaining(at: t0 + 299) == 1.0 / 12)
        #expect(w.remaining(at: t0 + 300) == 0)
        #expect(!w.isWarm(at: t0 + 301))
        // Every value is a whole number of steps.
        for s in stride(from: 0.0, through: 300, by: 7) {
            let r = w.remaining(at: t0 + s) * 12
            #expect(r == r.rounded())
        }
    }

    @Test func oneHourTTLLastsAnHour() {
        let w = CacheWarmth(ttl: .oneHour, lastResponse: t0)
        #expect(w.isWarm(at: t0 + 3000))
        #expect(!w.isWarm(at: t0 + 3601))
    }

    @Test func hitRatioIsCacheReadsOverContext() {
        let u = Usage(inputTokens: 0, outputTokens: 10, cacheReadInputTokens: 90, cacheCreationInputTokens: 10,
                      cacheCreation5mTokens: 10, cacheCreation1hTokens: 0)
        #expect(CacheWarmth.hitRatio(u) == 0.9)
        #expect(CacheWarmth.from(ttl: nil, lastResponse: t0, usage: nil)?.ttl == .fiveMinutes)
        #expect(CacheWarmth.from(ttl: "1h", lastResponse: nil, usage: nil) == nil)
    }
}
