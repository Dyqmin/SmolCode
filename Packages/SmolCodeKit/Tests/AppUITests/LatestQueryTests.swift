import Testing
@testable import AppUI

/// Searches run off the main actor: only the answer to the last query counts, whatever order they come in.
@MainActor
struct LatestQueryTests {
    /// Answers when told to, ignoring cancellation, as a query that's too far along would.
    private actor Gate {
        private var open = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func pass() async { if !open { await withCheckedContinuation { waiting.append($0) } } }
        func release() { open = true; waiting.forEach { $0.resume() }; waiting = [] }
    }

    @Test func aLateAnswerToAnEarlierQueryIsDropped() async {
        let latest = LatestQuery<String>(), gate = Gate()
        var applied: [String] = []
        latest.run { await gate.pass(); return "old" } then: { applied.append($0) }
        latest.run { "new" } then: { applied.append($0) }
        #expect(latest.isPending)
        await latest.settled()
        await gate.release()
        for _ in 0..<50 { await Task.yield() }
        #expect(applied == ["new"] && !latest.isPending)
    }

    @Test func aCancelledQueryAppliesNothing() async {
        let latest = LatestQuery<String>(), gate = Gate()
        var applied: [String] = []
        latest.run { await gate.pass(); return "old" } then: { applied.append($0) }
        latest.cancel()
        await gate.release()
        for _ in 0..<50 { await Task.yield() }
        #expect(applied.isEmpty && !latest.isPending)
    }

    @Test func aPickersKeysWaitForTheRowsOfTheCurrentQuery() async {
        let gate = Gate()
        var chosen: [String] = []
        let picker = PickerModel(placeholder: "", search: { q in
            { if q == "re" { await gate.pass() }; return (0..<3).map { PickerEntry(id: "\(q)\($0)", title: q) } }
        }, onChoose: { chosen.append($0.id) })
        #expect(!picker.isLoaded)
        await picker.settled()
        #expect(picker.isLoaded && picker.rows.map(\.id) == ["0", "1", "2"])
        picker.query = "re"
        picker.move(1)
        picker.chooseHighlighted()
        #expect(chosen.isEmpty && picker.rows.map(\.id) == ["0", "1", "2"])  // the last rows stay, and aren't chosen from
        await gate.release()
        await picker.settled()
        #expect(chosen == ["re1"])

        picker.query = "x"
        picker.chooseHighlighted()
        picker.query = "xy"  // typing on takes the Return back
        await picker.settled()
        #expect(chosen == ["re1"] && picker.rows.first?.id == "xy0")

        picker.query = "z"
        picker.chooseHighlighted()
        picker.cancel()
        for _ in 0..<50 { await Task.yield() }
        #expect(chosen == ["re1"])
    }

    @Test func theQuickCheckOfAFuzzyMatchLosesNothing() {
        #expect(FuzzyMatcher.score("cafe", in: "Café au lait, e") != nil)
        #expect(FuzzyMatcher.score("é", in: "Cafe\u{301}") != nil)
        #expect(FuzzyMatcher.score("e", in: "Cafe\u{301}") == nil)
        #expect(FuzzyMatcher.score("fix-1", in: "Fix the cart - 1") != nil)
        #expect(FuzzyMatcher.score("tac", in: "cat") == nil)
    }
}
