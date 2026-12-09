import Foundation
import Testing
@testable import Highlighting

/// The substrings of `text` highlighted with `role`.
private func texts(_ text: String, _ language: String, role: String) throws -> [String] {
    let ns = text as NSString
    let language = try #require(CodeLanguage(language))
    return Highlighter.shared.spans(for: text, language: language)
        .filter { $0.name == role }
        .map { ns.substring(with: $0.range) }
}

struct LanguageTests {
    @Test func fenceTags() {
        #expect(CodeLanguage(fenceTag: "ts")?.id == "ts")
        #expect(CodeLanguage(fenceTag: "Shell")?.id == "shell")
        #expect(CodeLanguage(fenceTag: "console")?.id == "shellscript")
        #expect(CodeLanguage(fenceTag: "ruby") != nil)
        #expect(CodeLanguage(fenceTag: "not-a-language") == nil)
        #expect(CodeLanguage(fenceTag: nil) == nil)
        #expect(CodeLanguage(fenceTag: " ") == nil)
    }

    /// A Markdown line in a fenced block takes the block's language (Find in Files rows highlight one line).
    @Test func fencedBlockAroundAMarkdownLine() {
        let md = """
        # Title
        ```ts
        export class A {}
        ``` not a close
        still ts
        ```
        prose
          ~~~~ python extra
          def f(): pass
          ~~~~
        ```nosuchlanguage
        x
        """
        #expect(CodeLanguage(path: "notes.md")?.isMarkdown == true)
        #expect(CodeLanguage.fenced(line: 1, in: md) == nil)
        #expect(CodeLanguage.fenced(line: 2, in: md) == nil)  // the fence itself
        #expect(CodeLanguage.fenced(line: 3, in: md)?.id == "ts")
        #expect(CodeLanguage.fenced(line: 5, in: md)?.id == "ts")  // a fence with text after it doesn't close
        #expect(CodeLanguage.fenced(line: 7, in: md) == nil)
        #expect(CodeLanguage.fenced(line: 9, in: md)?.id == "python")
        #expect(CodeLanguage.fenced(line: 12, in: md) == nil)  // no grammar
    }

    @Test func paths() {
        #expect(CodeLanguage(path: "/a/b/CartTotal.tsx")?.id == "tsx")
        #expect(CodeLanguage(path: "/a/Package.swift")?.id == "swift")
        #expect(CodeLanguage(path: "/a/b/app.component.html")?.id == "angular-html")
        #expect(CodeLanguage(path: "/a/b/app.component.ts")?.id == "angular-ts")
        #expect(CodeLanguage(path: "/a/App.vue")?.id == "vue")
        #expect(CodeLanguage(path: "/a/Page.svelte")?.id == "svelte")
        #expect(CodeLanguage(path: "/a/index.astro")?.id == "astro")
        #expect(CodeLanguage(path: "/a/main.rs")?.id == "rs")
        #expect(CodeLanguage(path: "/a/config.yml")?.id == "yml")
        #expect(CodeLanguage(path: "/a/util.h")?.id == "c")
        #expect(CodeLanguage(path: "/a/Dockerfile")?.id == "docker")
        #expect(CodeLanguage(path: "/a/README") == nil)
    }

    /// Grammars under the GPL or without a known licence aren't shipped (grammar-policy.json).
    @Test func licenceFilteredGrammarsAreAbsent() {
        #expect(CodeLanguage("nginx") == nil)
        #expect(CodeLanguage("ada") == nil)
    }
}

struct RoleTests {
    /// The languages the tree-sitter highlighter had (ADR 0034) still highlight, strings included.
    @Test(arguments: [
        ("swift", "let x = 1 // note\nfunc f() -> String { \"hi\" }"),
        ("python", "def f(x):\n    return 'hi'  # note"),
        ("javascript", "const x = 1; function f() { return 'hi' }"),
        ("typescript", "const x: number = 1; function f(): string { return 'hi' }"),
        ("tsx", "const A = () => <div className=\"a\">hi</div>"),
        ("json", "{\"a\": 1, \"b\": [true, null], \"c\": \"hi\"}"),
        ("bash", "echo \"hi\" | grep h # note"),
    ])
    func formerLanguagesHighlight(_ language: String, _ code: String) throws {
        let spans = Highlighter.shared.spans(for: code, language: try #require(CodeLanguage(language)))
        #expect(!spans.isEmpty)
        #expect(spans.allSatisfy { $0.range.location >= 0 && NSMaxRange($0.range) <= code.utf16.count })
        #expect(spans.contains { $0.name.hasPrefix("string") }, "no string span: \(Set(spans.map(\.name)))")
    }

    @Test func swift() throws {
        let code = """
        import Foundation
        /// Docs
        struct Point { let x = 42; func len() -> String { "hi \\(x)" } }
        """
        #expect(try texts(code, "swift", role: "keyword").contains("struct"))
        #expect(try texts(code, "swift", role: "keyword").contains("let"))
        #expect(try texts(code, "swift", role: "number") == ["42"])
        #expect(try texts(code, "swift", role: "comment").contains { $0.contains("Docs") })
        #expect(try texts(code, "swift", role: "function").contains("len"))
        #expect(try texts(code, "swift", role: "type").contains("String"))
    }

    @Test func angularControlFlow() throws {
        let code = """
        @if (user.isLoggedIn) {
          <p>{{ user.name | uppercase }}</p>
        } @else {
          <button (click)="login()">Log in</button>
        }
        @for (item of items; track item.id) { <li>{{ item }}</li> }
        """
        let keywords = try texts(code, "angular-html", role: "keyword")
        for word in ["@if", "@else", "@for", "track"] {
            #expect(keywords.contains(word), "\(word) in \(keywords)")
        }
        #expect(try texts(code, "angular-html", role: "tag").contains("button"))
        #expect(try texts(code, "angular-html", role: "attribute").contains { $0.contains("click") })
    }

    @Test func vue() throws {
        let code = """
        <template><div v-if="ok" :class="cls">{{ msg }}</div></template>
        <script setup lang="ts">const msg = ref<string>('hi')</script>
        """
        #expect(try texts(code, "vue", role: "tag").contains("div"))
        #expect(try texts(code, "vue", role: "keyword").contains("const"))
        #expect(try texts(code, "vue", role: "string").contains { $0.contains("hi") })
    }

    /// TextMate-bundle grammars ship (verified licence, grammar-policy.json).
    @Test func yaml() throws {
        #expect(try texts("name: smol\ncount: 3 # note", "yaml", role: "comment").contains { $0.contains("note") })
    }
}

struct OffsetTests {
    /// Ranges are UTF-16 offsets into the text as given, past emoji and composed characters.
    @Test func utf16() throws {
        let code = "let a = \"😀 é\"; let b = 1"
        #expect(try texts(code, "swift", role: "number") == ["1"])
        #expect(try texts(code, "swift", role: "string").joined().contains("😀 é"))
    }

    /// giallo normalizes CRLF and CR to LF; ranges still point into the original text.
    @Test(arguments: ["\n", "\r\n", "\r"])
    func lineEndings(_ newline: String) throws {
        let code = ["let a = 1", "let b = 22", "let c = 333"].joined(separator: newline)
        #expect(try texts(code, "swift", role: "number") == ["1", "22", "333"])
    }

    @Test func spansDontOverlapAndSkipWhitespace() throws {
        let code = String(repeating: "  func f(a: Int) -> Int { return a + 1 } // x\n", count: 50)
        let spans = Highlighter.shared.spans(for: code, language: try #require(CodeLanguage("swift")))
        let ns = code as NSString
        for (a, b) in zip(spans, spans.dropFirst()) { #expect(NSMaxRange(a.range) <= b.range.location) }
        #expect(spans.allSatisfy { !ns.substring(with: $0.range).hasPrefix(" ") })
    }
}

struct LimitTests {
    @Test func tooLongStaysPlain() throws {
        let big = String(repeating: "x", count: Highlighter.maxLength + 1)
        #expect(Highlighter.shared.spans(for: big, language: try #require(CodeLanguage("json"))).isEmpty)
    }

    @Test func emptyText() throws {
        #expect(Highlighter.shared.spans(for: "", language: try #require(CodeLanguage("swift"))).isEmpty)
    }

    /// About 5,000 lines of TypeScript, just under `maxLength`: well under a second (≈50 ms in Release).
    @Test func largeSnippetIsFast() throws {
        let line = "export const value: Record<string, number> = { a: 1, b: \"two\" }; // c\n"
        let code = String(repeating: line, count: Highlighter.maxLength / line.utf16.count)
        let language = try #require(CodeLanguage("typescript"))
        Highlighter.shared.warmUp()
        var spans: [HighlightSpan] = []
        let elapsed = ContinuousClock().measure { spans = Highlighter.shared.spans(for: code, language: language) }
        #expect(spans.count > 10_000)
        #expect(elapsed < .seconds(1))
    }

    @Test func concurrentCallsAgree() async throws {
        let code = String(repeating: "func f() -> Int { return 1 }\n", count: 500)
        let language = try #require(CodeLanguage("swift"))
        let counts = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<8 { group.addTask { Highlighter.shared.spans(for: code, language: language).count } }
            return await group.reduce(into: [Int]()) { $0.append($1) }
        }
        #expect(Set(counts).count == 1 && counts[0] > 0)
    }
}

struct MarkupTests {
    @Test func markdownHeadings() throws {
        #expect(try texts("# Title\n\nSome text", "markdown", role: "markup.heading").joined().contains("Title"))
    }
}

/// Lines over `maxLineLength` (minified code) stay plain; the lines around them highlight at their own offsets.
struct LongLineTests {
    @Test func aLongLineStaysPlainAndTheOthersKeepTheirPlaces() throws {
        let long = "var a=\"x\";" + String(repeating: "b=\"y\";", count: Highlighter.maxLineLength / 6)
        let text = "let s = \"one\"\n" + long + "\nlet t = \"two\"\n"
        let ns = text as NSString
        let longRange = ns.range(of: long)
        let spans = Highlighter.shared.spans(for: text, language: try #require(CodeLanguage("javascript")))
        #expect(!spans.isEmpty)
        #expect(spans.allSatisfy { NSIntersectionRange($0.range, longRange).length == 0 })
        let strings = spans.filter { $0.name.hasPrefix("string") }.map { ns.substring(with: $0.range) }
        #expect(strings.contains { $0.contains("one") })
        #expect(strings.contains { $0.contains("two") })
        #expect(Highlighter.shared.packedSpans(for: text, language: try #require(CodeLanguage("javascript"))).count == spans.count)
    }

    @Test func cuttingKeepsTheLineBreaks() {
        let long = String(repeating: "é😀", count: Highlighter.maxLineLength)
        let text = "a\n" + long + "\nb\n" + long
        let (cut, cuts) = Highlighter.cuttingLongLines(text)
        #expect(cut == "a\n\nb\n")
        #expect(cuts == [.init(at: 2, removed: long.utf16.count), .init(at: 5, removed: long.utf16.count)])
        #expect(Highlighter.cuttingLongLines("short\nlines").cuts.isEmpty)
    }

    /// A whole minified file is one long line: no spans, and no time spent on it.
    @Test func aMinifiedFileIsQuick() throws {
        let text = String(repeating: "var e=require(\"fs\");function m(){return 1}", count: 6_000)
        let start = Date()
        #expect(Highlighter.shared.packedSpans(for: text, language: try #require(CodeLanguage("javascript"))).isEmpty)
        #expect(Date().timeIntervalSince(start) < 0.5)
    }
}
