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
}
