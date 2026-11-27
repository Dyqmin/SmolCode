import Testing
@testable import AppUI

struct SlashCommandRulesTests {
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
