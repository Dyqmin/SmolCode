import Foundation
import Testing
@testable import AppUI

/// The desktop app's comment formats (ADR 0071, 0072), as recorded in desktop transcripts (cli-facts).
struct ReviewTextTests {
    let cwd = URL(fileURLWithPath: "/Users/me/herdr-chat")

    @Test func pathsUnderPrivateTmpAreRelative() {
        let cwd = URL(fileURLWithPath: "/private/tmp/repo")
        #expect(ReviewText.relative("/private/tmp/repo/a/b.js", to: cwd) == "a/b.js")
        #expect(ReviewText.relative("/tmp/repo/b.js", to: cwd) == "b.js")
        #expect(ReviewText.relative("/elsewhere/b.js", to: cwd) == "/elsewhere/b.js")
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
