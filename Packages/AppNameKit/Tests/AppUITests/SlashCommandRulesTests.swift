import Testing
@testable import AppUI

struct SlashCommandRulesTests {
    @Test func restoringAPromptSplitsItsCommand() {
        #expect(SlashCommandRules.split("/review 123 --fast")! == ("review", "123 --fast"))
        #expect(SlashCommandRules.split("/compact")! == ("compact", ""))
        #expect(SlashCommandRules.split("/Users/me/file.txt is broken") == nil)
        #expect(SlashCommandRules.split("fix the cart") == nil)
        #expect(SlashCommandRules.split("/") == nil)
        // Round trip with serialize.
        let (n, a) = SlashCommandRules.split(SlashCommandRules.serialize(name: "plugin:x", args: " a b "))!
        #expect(n == "plugin:x" && a == "a b")
    }

    @Test func opensOnlyAtTheStart() {
        #expect(SlashCommandRules.query(for: "/", dismissed: false) == "")
        #expect(SlashCommandRules.query(for: "/rev", dismissed: false) == "rev")
        #expect(SlashCommandRules.query(for: "please /rev", dismissed: false) == nil)
    }

    @Test func literalTextEscapes() {
        #expect(SlashCommandRules.query(for: "/Users/me", dismissed: false) == nil)   // second slash: a path
        #expect(SlashCommandRules.query(for: "/rev ", dismissed: false) == nil)       // space without choosing
        #expect(SlashCommandRules.query(for: "/rev", dismissed: true) == nil)         // Esc closed it
        #expect(SlashCommandRules.dismissalStillApplies(to: "/re"))
        #expect(!SlashCommandRules.dismissalStillApplies(to: ""))
    }

    @Test func chipSerializes() {
        #expect(SlashCommandRules.serialize(name: "review", args: "  42 ") == "/review 42")
        #expect(SlashCommandRules.serialize(name: "compact", args: "") == "/compact")
    }
}
