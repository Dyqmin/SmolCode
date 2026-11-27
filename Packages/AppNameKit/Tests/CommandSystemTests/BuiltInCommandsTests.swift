import Testing
@testable import CommandSystem

struct BuiltInCommandsTests {
    @Test func withoutInitEverythingButNativePortsFallsBackToTheTerminal() {
        let entries = BuiltInCommands.entries(learned: nil)
        #expect(entries.count == BuiltInCommands.seed.count)
        #expect(entries.allSatisfy { $0.source == .builtIn })
        #expect(entries.filter { BuiltInCommands.native[$0.name] == nil }.allSatisfy { $0.handler == .terminalFallback })
        // Ported built-ins never need the terminal (M2 step 32).
        func handler(_ n: String) -> CommandHandler? { entries.first { $0.name == n }?.handler }
        #expect(handler("model") == .intent(.switchModel))
        #expect(handler("context") == .nativeView(.context))
        #expect(handler("usage") == .nativeView(.usage))
        #expect(handler("compact") == .prompt("/compact"))
    }

    @Test func initSlashCommandsRunHeadlessTheRestFallBack() {
        let learned = BuiltInCommands.Learned(
            slashCommands: ["compact", "context", "my-skill", "review-pr", "plugin:cmd", "brand-new"],
            terminalSlashCommands: ["doctor", "color"], skills: ["my-skill"], cliVersion: "2.1.332")
        let entries = BuiltInCommands.entries(learned: learned, fileBased: ["review-pr"])
        func handler(_ n: String) -> CommandHandler? { entries.first { $0.name == n }?.handler }
        #expect(handler("compact") == .prompt("/compact"))
        #expect(handler("context") == .nativeView(.context))  // native port wins over the init list
        #expect(handler("doctor") == .terminalFallback)
        #expect(handler("resume") == .terminalFallback)   // seed, not in slash_commands
        #expect(handler("brand-new") == .prompt("/brand-new"))  // learned from the CLI
        #expect(handler("my-skill") == nil)               // skills aren't built-ins
        #expect(handler("review-pr") == nil)              // discovered commands aren't built-ins
        #expect(handler("plugin:cmd") == nil)
    }
}
