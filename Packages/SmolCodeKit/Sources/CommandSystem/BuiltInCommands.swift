import Foundation

/// Built-in CLI commands (ADR 0014, roadmap step 20). A small seed list ships with the app; the real list is
/// learned from the headless `system/init` event: `slash_commands` minus skills are built-ins that run
/// headless (sent as a prompt); `terminal_slash_commands` and everything not in `slash_commands` run in the
/// terminal (`terminalFallback`).
public enum BuiltInCommands {
    /// The seed list (requirements.md, "Built-in command porting list"), with summaries.
    public static let seed: [(name: String, summary: String)] = [
        ("clear", "Clear the conversation"), ("compact", "Summarize and compact the conversation"),
        ("model", "Switch the model"), ("effort", "Set reasoning effort"), ("fast", "Toggle fast mode"),
        ("rename", "Rename the Session"), ("resume", "Resume another Session"), ("goal", "Work towards a goal until it's met"),
        ("context", "Show context usage"), ("usage", "Show plan usage"), ("cost", "Show cost"),
        ("status", "Show status"), ("insights", "Show insights"), ("recap", "Recap the Session"),
        ("mcp", "Manage MCP servers"), ("hooks", "Manage hooks"), ("agents", "Manage agents"),
        ("permissions", "Manage permissions"), ("memory", "Edit memory"), ("config", "Open settings"),
        ("output-style", "Set the output style"), ("doctor", "Check the installation"), ("color", "Set the color"),
        ("focus", "Focus mode"), ("reload-plugins", "Reload plugins"), ("login", "Log in"), ("logout", "Log out"),
        ("ide", "Connect an IDE"), ("terminal-setup", "Set up the terminal"), ("init", "Create a CLAUDE.md"),
        ("review", "Review a pull request"), ("security-review", "Security review"), ("import", "Import"),
        ("autocompact", "Toggle auto-compact"), ("plan", "Plan before changing anything"),
        ("btw", "Ask something on the side"),
    ]

    /// Built-ins ported to native handlers (M2 step 32), whatever the init event says. `/compact` runs
    /// headless as a prompt (it's in `slash_commands`), so it never needs the terminal.
    public static let native: [String: CommandHandler] = [
        "model": .intent(.switchModel),
        // Headless has no `/plan`; the app switches the mode over the control channel (ADR 0072).
        "plan": .intent(.planMode),
        // A side chat: a fork of the Session, shown in its own panel (ADR 0074).
        "btw": .intent(.sideChat),
        "goal": .intent(.goal),
        "context": .nativeView(.context),
        "usage": .nativeView(.usage),
        // Status, sign-in and the server list, natively (ADRs 0130, 0135); the TUI's /mcp needs no terminal.
        "mcp": .nativeView(.mcp),
        "compact": .prompt("/compact"),
    ]

    /// What the headless init event said, persisted so the Picker knows it before a process runs.
    public struct Learned: Sendable, Equatable, Codable {
        public var slashCommands: [String]
        public var terminalSlashCommands: [String]
        public var skills: [String]
        public var cliVersion: String?

        public init(slashCommands: [String], terminalSlashCommands: [String], skills: [String], cliVersion: String?) {
            self.slashCommands = slashCommands
            self.terminalSlashCommands = terminalSlashCommands
            self.skills = skills
            self.cliVersion = cliVersion
        }
    }

    /// Built-in entries. `fileBased` are the discovered names (custom commands, skills, plugins), which the
    /// init lists include too and which aren't built-ins.
    public static func entries(learned: Learned?, fileBased: Set<String> = []) -> [CommandEntry] {
        let summaries = Dictionary(seed.map { ($0.name, $0.summary) }, uniquingKeysWith: { a, _ in a })
        var names = seed.map(\.name)
        var headless = Set<String>()
        if let learned {
            let notBuiltIn = Set(learned.skills).union(fileBased)
            headless = Set(learned.slashCommands).subtracting(notBuiltIn).subtracting(learned.terminalSlashCommands)
            for name in learned.slashCommands + learned.terminalSlashCommands
            where !notBuiltIn.contains(name) && !name.contains(":") && !names.contains(name) {
                names.append(name)
            }
        }
        return names.map { name in
            CommandEntry(name: name, summary: summaries[name], source: .builtIn, scope: nil,
                         handler: native[name] ?? (headless.contains(name) ? .prompt("/\(name)") : .terminalFallback))
        }
    }
}
