import Foundation
import Testing
@testable import AppUI

struct FuzzyMatcherTests {
    @Test func subsequenceMatches() {
        #expect(FuzzyMatcher.score("rev", in: "review") != nil)
        #expect(FuzzyMatcher.score("rvw", in: "review") != nil)
        #expect(FuzzyMatcher.score("xyz", in: "review") == nil)
        #expect(FuzzyMatcher.score("REV", in: "review") != nil)
    }

    @Test func prefixAndWordStartsRankHigher() throws {
        let prefix = try #require(FuzzyMatcher.score("rev", in: "review"))
        let middle = try #require(FuzzyMatcher.score("rev", in: "prerevision"))
        #expect(prefix > middle)
        let wordStart = try #require(FuzzyMatcher.score("sr", in: "security-review"))
        let scattered = try #require(FuzzyMatcher.score("sr", in: "subscriber"))
        #expect(wordStart > scattered)
    }

    @Test func emptyQueryOrdersByRecencyThenSource() {
        let entries = ["a", "b", "c"].map { PickerEntry(id: $0, title: $0) }
        let ranked = FuzzyMatcher.rank(entries, query: "", recency: ["c": Date()])
        #expect(ranked.map(\.id) == ["c", "a", "b"])
    }

    @Test func queryFiltersAndKeywordsCount() {
        let entries = [PickerEntry(id: "1", title: "Client X", keywords: "/code/frontend"),
                       PickerEntry(id: "2", title: "Side projects")]
        #expect(FuzzyMatcher.rank(entries, query: "front").map(\.id) == ["1"])
        #expect(FuzzyMatcher.rank(entries, query: "side").map(\.id) == ["2"])
    }
}

@MainActor
struct PickerModelTests {
    @Test func navigationWrapsAndChooses() {
        var chosen: String?
        let model = PickerModel(placeholder: "x", source: { ["a", "b"].map { PickerEntry(id: $0, title: $0) } }) { chosen = $0.id }
        model.move(-1)
        #expect(model.highlighted == 1)
        model.chooseHighlighted()
        #expect(chosen == "b")
        model.query = "a"
        #expect(model.rows.map(\.id) == ["a"])
        #expect(model.highlighted == 0)
    }
}
