import Testing
@testable import ReadModel

/// Code comments in prompts (ADR 0114; cli-facts, "Code comments in prompts").
struct PromptCommentsTests {
    /// The desktop app's prompt, as sent (CLI 2.1.335, 2026-12-05).
    private let desktop = "In `tools/collect_assets.py` at line 14:\n```python\nimport sys\n```\nHmm very interesting\n\n"
        + "In `tools/collect_assets.py` at line 16:\n```python\nROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))\n```\n"
        + "this is also nice"

    @Test func readsTheDesktopAppsComments() {
        let p = PromptComments.parse(desktop)
        #expect(p.comments == [
            .init(path: "tools/collect_assets.py", line: 14, language: "python", code: "import sys", text: "Hmm very interesting"),
            .init(path: "tools/collect_assets.py", line: 16, language: "python",
                  code: "ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))", text: "this is also nice"),
        ])
        #expect(p.body.isEmpty)
        #expect(PromptComments.body(of: desktop) == "Hmm very interesting\nthis is also nice")
    }

    @Test func roundTripsWithAMessage() {
        let comments = [PromptComments.Comment(path: "a b/x.ts", line: 3, language: "typescript", code: "  let a = `x`", text: "one\ntwo")]
        let text = PromptComments.prompt("fix it\n\nplease", commenting: comments)
        let p = PromptComments.parse(text)
        #expect(p.comments == comments && p.body == "fix it\n\nplease")
        #expect(PromptComments.body(of: text) == "fix it\n\nplease")
    }

    @Test func readsARangeOfLines() {
        let text = "In `tools/collect_assets.py` at lines 16-18:\n```python\nROOT = 1\nMANIFEST = 2\nASSETS = 3\n```\nmy comment"
        let p = PromptComments.parse(text)
        #expect(p.comments == [.init(path: "tools/collect_assets.py", line: 16, lastLine: 18, language: "python",
                                     code: "ROOT = 1\nMANIFEST = 2\nASSETS = 3", text: "my comment")])
        #expect(PromptComments.prompt("", commenting: p.comments) == text)
    }

    @Test func notesLoseBlankLines() {
        #expect(PromptComments.note("  one\n\n  \ntwo  ") == "one\ntwo")
    }

    @Test func leavesLookalikesAsText() {
        for text in [
            "In `a.ts` at line 3: what does this do?",
            "In `a.ts` at line 3:\nno fence",
            "In `a.ts` at line 3:\n```ts\nunclosed",
            "In `a.ts` at line 3:\n```ts\ncode\n```\n\nno note",
            "plain text",
        ] {
            let p = PromptComments.parse(text)
            #expect(p.comments.isEmpty && p.body == text)
            #expect(PromptComments.body(of: text) == text)
        }
    }
}
