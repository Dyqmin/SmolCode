import CommandSystem
import Foundation
import Testing
@testable import AppUI

struct SlashCommandRulesTests {
    @MainActor @Test func restoringAPromptSplitsItsCommand() {
        let commands = CommandRegistry()
        commands.setEntries([CommandEntry(name: "review", source: .builtIn, handler: .prompt("/review")),
                             CommandEntry(name: "plugin:x", source: .plugin, handler: .prompt("/plugin:x")),
                             CodexCommands.skill(name: "greet", summary: nil, scope: .user, file: URL(fileURLWithPath: "/s"))], for: .discovered)
        func split(_ text: String) -> [String]? { SlashCommandRules.split(text, commands).map { [$0.entry.name, $0.args] } }
        #expect(split("/review 123 --fast") == ["review", "123 --fast"] && split("/review") == ["review", ""])
        // A harness's own spelling, and the one shown on the Chip.
        #expect(split("$greet Ada") == ["greet", "Ada"] && split("/greet") == ["greet", ""])
        #expect(split("$HOME is unset") == nil && split("greet Ada") == nil && split("/unknown") == nil)
        #expect(split("/Users/me/file.txt is broken") == nil)
        #expect(split("fix the cart") == nil)
        #expect(split("/") == nil && split("") == nil)
        // Round trip with serialize.
        #expect(split(SlashCommandRules.serialize("/plugin:x", args: " a b ")) == ["plugin:x", "a b"])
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
        #expect(SlashCommandRules.serialize("/review", args: "  42 ") == "/review 42")
        #expect(SlashCommandRules.serialize("/compact", args: "") == "/compact")
    }
}
