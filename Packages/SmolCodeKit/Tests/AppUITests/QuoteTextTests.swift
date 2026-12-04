import Testing
@testable import AppUI

struct QuoteTextTests {
    @Test func aReplySelectionLosesWhatTheLayoutAdded() {
        // Thin spaces padding inline code, zero-width spaces where it may wrap, a line separator, edges.
        let selected = "\n Run \u{2009}swift.\u{200B}build\u{2009} first\u{2028}then test \n"
        #expect(QuoteText.clean(selected) == "Run swift.build first\nthen test")
    }
}
