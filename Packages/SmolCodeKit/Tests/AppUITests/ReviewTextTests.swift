import Foundation
import Testing
@testable import AppUI

/// The desktop app's comment formats (ADR 0071, 0072), as recorded in desktop transcripts (cli-facts).
struct ReviewTextTests {
    let cwd = URL(fileURLWithPath: "/Users/me/herdr-chat")

    @Test func diffCommentsMatchTheDesktopPrompt() {
        let path = "/Users/me/herdr-chat/herdr-app/mods/chat/util.js"
        let comments = [
            DiffComment(path: path, line: 177, lineText: "// host", text: "adding a comment to line 177", anchor: "a"),
            DiffComment(path: path, line: 183, lineText: "  const small = thumb;", text: "second", anchor: "b"),
        ]
        #expect(ReviewText.prompt("nice!!!", comments: comments, cwd: cwd) == """
        In `herdr-app/mods/chat/util.js` at line 177:
        ```javascript
        // host
        ```
        adding a comment to line 177

        In `herdr-app/mods/chat/util.js` at line 183:
        ```javascript
          const small = thumb;
        ```
        second


        nice!!!
        """)
    }

    @Test func pathsUnderPrivateTmpAreRelative() {
        let cwd = URL(fileURLWithPath: "/private/tmp/repo")
        #expect(ReviewText.relative("/private/tmp/repo/a/b.js", to: cwd) == "a/b.js")
        #expect(ReviewText.relative("/tmp/repo/b.js", to: cwd) == "b.js")
        #expect(ReviewText.relative("/elsewhere/b.js", to: cwd) == "/elsewhere/b.js")
    }

    @Test func aCommentWithoutALineNumberAndNoTypedText() {
        let c = DiffComment(path: "/elsewhere/a.rb", line: nil, lineText: "x", text: "why?", anchor: "a")
        #expect(ReviewText.prompt("  ", comments: [c], cwd: cwd) == "In `/elsewhere/a.rb`:\n```ruby\nx\n```\nwhy?")
        #expect(ReviewText.prompt("hi", comments: [], cwd: cwd) == "hi")
    }

    @Test func planCommentsMatchTheDesktopDenyMessage() {
        let comments = [
            PlanComment(quote: "wants", text: "yeah", range: NSRange(location: 0, length: 5)),
            PlanComment(quote: "Revert only line 63.\nMore.", text: "hmm ok", range: NSRange(location: 9, length: 3)),
        ]
        #expect(ReviewText.revision(comments, note: "") == """
        On selected text:
        > wants
        yeah

        On selected text:
        > Revert only line 63.
        > More.
        hmm ok
        """)
        #expect(ReviewText.revision([], note: " shorter please ") == "shorter please")
    }
}
