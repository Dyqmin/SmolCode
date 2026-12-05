import Testing
@testable import ReadModel

struct PromptQuotesTests {
    @Test func theDesktopAppsSendReplyFormat() {
        let p = PromptQuotes.parse("<!-- reply -->\n> Hey! Doing well, thanks\n\nthis is a quote with \"Send Reply\"")
        #expect(p.quotes == [.init(kind: .reply, text: "Hey! Doing well, thanks")])
        #expect(p.body == "this is a quote with \"Send Reply\"")
    }

    @Test func theDesktopAppsAddToPromptFormatKeepsTheMessagesLines() {
        let p = PromptQuotes.parse("<!-- reply 1 -->\n> Doing well, thanks\n\nthis is quote\n\n\nthis is a prompt")
        #expect(p.quotes == [.init(kind: .reply, text: "Doing well, thanks")])
        #expect(p.body == "this is quote\n\n\nthis is a prompt")
    }

    @Test func aSideChatsExcerpt() {
        let p = PromptQuotes.parse("<!-- attach -->\n> Hey! Doing well\n\nwhat does this mean?")
        #expect(p.quotes == [.init(kind: .attach, text: "Hey! Doing well")])
        #expect(p.body == "what does this mean?")
    }

    @Test func multiLineAndSeveralQuotesRoundTrip() {
        let text = PromptQuotes.prompt("both?", quoting: ["one\n\ntwo", "three"], kind: .reply)
        #expect(text == "<!-- reply 1 -->\n> one\n>\n> two\n\n<!-- reply 2 -->\n> three\n\nboth?")
        let p = PromptQuotes.parse(text)
        #expect(p.quotes.map(\.text) == ["one\n\ntwo", "three"])
        #expect(p.body == "both?")
        #expect(PromptQuotes.prompt("q", quoting: ["x"], kind: .attach) == "<!-- attach -->\n> x\n\nq")
    }

    @Test func anythingElseIsLeftAsText() {
        for text in ["plain", "<!-- reply -->\nno quote line", "<!-- note -->\n> x\n\ny", "> just a blockquote\n\nhi"] {
            let p = PromptQuotes.parse(text)
            #expect(p.quotes.isEmpty)
            #expect(p.body == text)
        }
        #expect(PromptQuotes.prompt("hi", quoting: [" "], kind: .reply) == "hi")
    }

    @Test func titlesUseTheMessage() {
        #expect(PromptQuotes.body(of: "<!-- reply 1 -->\n> quoted\n\nthe message") == "the message")
        #expect(PromptQuotes.body(of: "<!-- reply 1 -->\n> only a quote") == "<!-- reply 1 -->\n> only a quote")
    }

    /// "Attach as context" in the desktop app's file viewer (CLI 2.1.335, 2026-12-05).
    @Test func readsCodeAttachedAsContext() {
        let text = "<!-- attach: /Users/me/projects/app/tools/collect_assets.py:L17 -->\n> MANIFEST = os.path.join(ROOT, \"tools\", \"assets.txt\")\n\nhmm?"
        let p = PromptQuotes.parse(text)
        #expect(p.quotes == [.init(kind: .attach, text: "MANIFEST = os.path.join(ROOT, \"tools\", \"assets.txt\")",
                                   source: "/Users/me/projects/app/tools/collect_assets.py:L17")])
        #expect(p.body == "hmm?")
        #expect(PromptQuotes.Location("/Users/me/projects/app/tools/collect_assets.py:L17")
                == .init(path: "/Users/me/projects/app/tools/collect_assets.py", line: 17))
        #expect(PromptQuotes.prompt("hmm?", quotes: p.quotes) == text)
    }

    @Test func rangesAndMixedQuotes() {
        #expect(PromptQuotes.Location("/a/b c.ts:L16-L18") == .init(path: "/a/b c.ts", line: 16, lastLine: 18))
        #expect(PromptQuotes.Location("/a/b.ts:L16-18") == .init(path: "/a/b.ts", line: 16, lastLine: 18))
        #expect(PromptQuotes.Location("/a/b.ts") == nil)
        let text = PromptQuotes.prompt("both", quotes: [
            .init(kind: .reply, text: "said"), .init(kind: .attach, text: "a\nb", source: "/x.ts:L1-L2"),
        ])
        #expect(text == "<!-- reply 1 -->\n> said\n\n<!-- attach: /x.ts:L1-L2 -->\n> a\n> b\n\nboth")
        #expect(PromptQuotes.parse(text).quotes.count == 2)
    }

    /// An attached range, as the desktop app sent it (CLI 2.1.335, 2026-12-05): the selection as is, cut mid-line.
    @Test func readsAnAttachedRange() {
        let text = "<!-- attach: /Users/me/app/tools/collect_assets.py:L11-L14 -->\n> import glob\n> import os\n> import shutil\n> import s\n\nokay?"
        let p = PromptQuotes.parse(text)
        #expect(p.quotes.first?.text == "import glob\nimport os\nimport shutil\nimport s" && p.body == "okay?")
        #expect(p.quotes.first?.source.flatMap(PromptQuotes.Location.init)
                == .init(path: "/Users/me/app/tools/collect_assets.py", line: 11, lastLine: 14))
        #expect(PromptQuotes.prompt("okay?", quotes: p.quotes) == text)
    }
}
