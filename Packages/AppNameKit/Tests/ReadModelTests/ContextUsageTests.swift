import Testing
@testable import ReadModel

struct ContextUsageTests {
    @Test func tokensInContextCountInputAndBothCacheKinds() {
        let u = Usage(inputTokens: 3, outputTokens: 500, cacheReadInputTokens: 40_000, cacheCreationInputTokens: 2_000,
                      cacheCreation5mTokens: 2_000, cacheCreation1hTokens: 0)
        #expect(ContextUsage.tokens(of: u) == 42_003)  // output tokens aren't context yet
    }

    @Test func windowComesFromSuffixThenLearnedThenFallback() {
        #expect(ContextWindows.window(for: "claude-opus-5-5[1m]", learned: [:]) == (1_000_000, false))
        #expect(ContextWindows.window(for: "claude-haiku-5-5", learned: ["claude-haiku-5-5": 1_000_000]) == (1_000_000, false))
        // A learned base id covers the suffixed one too.
        #expect(ContextWindows.window(for: "claude-sonnet-5-5[x]", learned: ["claude-sonnet-5-5": 500_000]) == (500_000, false))
        #expect(ContextWindows.window(for: "claude-unknown", learned: [:]) == (200_000, true))
        #expect(ContextWindows.window(for: nil, learned: [:]).assumed)
        // Known models need no headless turn: the desktop app's Sessions on opus-5-5 have 1M.
        #expect(ContextWindows.window(for: "claude-opus-5-5", learned: [:]) == (1_000_000, false))
    }

    @Test func aContextLargerThanTheWindowProvesABiggerOne() {
        // 212,273 tokens can't fit a 200K window (the desktop app showed 21% of 1M).
        #expect(ContextWindows.window(for: "claude-unknown", learned: [:], tokens: 212_273) == (1_000_000, true))
        #expect(ContextWindows.window(for: "claude-unknown", learned: [:], tokens: 100_000) == (200_000, true))
    }

    @Test func fractionIsClampedAndSafe() {
        #expect(ContextUsage(tokens: 300_000, window: 200_000).fraction == 1)
        #expect(ContextUsage(tokens: 50_000, window: 200_000).fraction == 0.25)
        #expect(ContextUsage(tokens: 5, window: 0).fraction == 0)
    }
}
