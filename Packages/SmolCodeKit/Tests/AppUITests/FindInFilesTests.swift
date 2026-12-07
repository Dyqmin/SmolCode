import Foundation
import Files
import Highlighting
import SwiftUI
import Testing
@testable import AppUI

@MainActor
struct MatchRowTextTests {
    private func marked(_ s: AttributedString) -> [String] {
        s.runs.filter { $0.backgroundColor != nil }.map { String(s[$0.range].characters) }
    }

    @Test func dropsLeadingBlanksAndMarksEveryMatch() {
        let match = ContentMatch(path: "a.ts", line: 3, text: "    let a = needle + needle", ranges: [12..<18, 21..<27])
        let text = MatchRow.attributed(match)
        #expect(String(text.characters) == "let a = needle + needle")
        #expect(marked(text) == ["needle", "needle"])
    }

    @Test func startsALongLineNearItsMatch() {
        let line = String(repeating: "x", count: 200) + "needle"
        let text = MatchRow.attributed(ContentMatch(path: "a.txt", line: 1, text: line, ranges: [200..<206]))
        #expect(String(text.characters).hasPrefix("…"))
        #expect(String(text.characters).count == 1 + 30 + 6)
        #expect(marked(text) == ["needle"])
    }

    @Test func colorsTheLineAndKeepsTheMarks() throws {
        let line = "  let needle = \"text\""
        let match = ContentMatch(path: "a.ts", line: 1, text: line, ranges: [6..<12])
        let spans = Highlighter.shared.spans(for: line, language: try #require(CodeLanguage(path: "a.ts")))
        #expect(!spans.isEmpty)
        let text = MatchRow.attributed(match, spans: spans)
        #expect(text.runs.contains { $0.foregroundColor != nil })
        #expect(marked(text) == ["needle"])
    }
}
