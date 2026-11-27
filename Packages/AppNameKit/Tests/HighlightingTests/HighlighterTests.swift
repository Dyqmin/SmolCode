import Foundation
import Testing
@testable import Highlighting

struct HighlighterTests {
    static let samples: [CodeLanguage: String] = [
        .swift: "let x = 1 // note\nfunc f() -> String { \"hi\" }",
        .python: "def f(x):\n    return 'hi'  # note",
        .javascript: "const x = 1; function f() { return 'hi' }",
        .typescript: "const x: number = 1; function f(): string { return 'hi' }",
        .tsx: "const A = () => <div className=\"a\">hi</div>",
        .json: "{\"a\": 1, \"b\": [true, null]}",
        .bash: "echo \"hi\" | grep h # note",
    ]

    @Test(arguments: CodeLanguage.allCases)
    func everyLanguageHighlights(_ language: CodeLanguage) throws {
        let text = try #require(Self.samples[language])
        let spans = Highlighter.shared.spans(for: text, language: language)
        #expect(!spans.isEmpty, "no spans for \(language)")
        let length = text.utf16.count
        #expect(spans.allSatisfy { $0.range.location >= 0 && NSMaxRange($0.range) <= length })
        #expect(spans.contains { $0.name.hasPrefix("string") }, "no string span for \(language): \(Set(spans.map(\.name)))")
    }

    @Test func languageDetection() {
        #expect(CodeLanguage(fenceTag: "ts") == .typescript)
        #expect(CodeLanguage(fenceTag: "Shell") == .bash)
        #expect(CodeLanguage(fenceTag: "ruby") == nil)
        #expect(CodeLanguage(fenceTag: nil) == nil)
        #expect(CodeLanguage(path: "/a/b/CartTotal.tsx") == .tsx)
        #expect(CodeLanguage(path: "/a/Package.swift") == .swift)
        #expect(CodeLanguage(path: "/a/README") == nil)
    }

    @Test func tooLongStaysPlain() {
        let big = String(repeating: "x", count: Highlighter.maxLength + 1)
        #expect(Highlighter.shared.spans(for: big, language: .json).isEmpty)
    }
}
