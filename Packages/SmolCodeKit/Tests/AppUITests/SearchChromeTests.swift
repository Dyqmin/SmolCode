import SwiftUI
import Testing
@testable import AppUI

/// Session search's scope key and match marks (ADR 0094).
@MainActor
struct SearchChromeTests {
    @Test func tabCyclesTheScopes() {
        #expect(SessionSearchScope.workspace.next == .all)
        #expect(SessionSearchScope.all.next == .unsorted)
        #expect(SessionSearchScope.unsorted.next == .workspace)
    }

    @Test func everyOccurrenceOfEachQueryWordIsMarked() {
        let marked = SearchHighlight.attributed("Review the review queue", query: "review q")
        let runs = marked.runs.filter { $0.backgroundColor != nil }.map { String(marked[$0.range].characters) }
        #expect(runs == ["Review", "review"])  // one-letter words aren't marked
    }
}
