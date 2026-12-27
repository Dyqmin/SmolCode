import AppCore
import Foundation

/// Codex's commands (codex-facts.md, "Skills, compacting and reviews"). Its TUI's own `/` commands aren't offered to other programs, so the
/// built-ins are the ones the app can do.
public enum CodexCommands {
    public static let builtIns: [CommandEntry] = [
        CommandEntry(name: "model", summary: "Switch the model", source: .builtIn, handler: .intent(.switchModel)),
        CommandEntry(name: "plan", summary: "Plan before changing anything", argumentHint: "what to plan; nothing: turn plan mode on or off", source: .builtIn, handler: .intent(.planMode)),
        CommandEntry(name: "btw", summary: "Ask something on the side", source: .builtIn, handler: .intent(.sideChat)),
        CommandEntry(name: "goal", summary: "Work towards a goal until it's met", argumentHint: "what should be true when it's done; nothing: show the goal",
                     source: .builtIn, handler: .intent(.goal)),
        CommandEntry(name: "mcp", summary: "Manage MCP servers", source: .builtIn, handler: .nativeView(.mcp)),
        CommandEntry(name: "compact", summary: "Summarize and compact the conversation", source: .builtIn, handler: .operation(.compact)),
        CommandEntry(name: "review", summary: "Review the uncommitted changes, a branch, a commit, or what you describe",
                     argumentHint: "against <branch>, commit <sha>, or in words; nothing: the uncommitted changes", source: .builtIn, handler: .operation(.review)),
    ]

    /// A skill is asked for as `$name` in the message: Codex then puts its text in front of the model at once.
    public static func skill(name: String, summary: String?, scope: CommandScope?, source: CommandSource = .skill, file: URL) -> CommandEntry {
        CommandEntry(name: name, summary: summary, source: source, scope: scope, handler: .prompt("$" + name), fileURL: file)
    }
}

/// Where Codex finds skills, read without a process. What only Codex knows (plugins, skills turned off in its config) isn't here:
/// a running Session's own list has it.
public struct CodexSkillRoots: CommandRoots {
    /// Codex's folder, `~/.codex`. The skills shared between agents are beside it, in `~/.agents`.
    public var home: URL
    public var repos: [URL]
    /// How deep a skill's folder may be.
    static let depth = 4

    /// The user's own folder: skills in its `.agents` are there with any `home`.
    public var user: URL

    public init(home: URL, repos: [URL] = [], user: URL? = nil) {
        (self.home, self.repos, self.user) = (home, repos, user ?? home.deletingLastPathComponent())
    }

    private var folders: [(url: URL, scope: CommandScope?)] {
        repos.flatMap { repo in [".agents/skills", ".codex/skills"].map { (repo.appending(path: $0), .project) } }
            + [(user.appending(path: ".agents/skills"), .user), (home.appending(path: "skills"), .user),
               (home.appending(path: "skills/.system"), nil)]  // Codex's own, which it puts there
    }

    public var watchedPaths: [URL] { folders.map(\.url) }

    public func discover() -> [CommandEntry] {
        CommandResolution.resolve(folders.flatMap { Self.skills(in: $0.url, scope: $0.scope) })
    }

    private static func skills(in root: URL, scope: CommandScope?, depth: Int = depth) -> [CommandEntry] {
        CommandDiscovery.subfolders(of: root).flatMap { folder -> [CommandEntry] in
            let file = folder.appending(path: "SKILL.md")
            guard let fm = CommandDiscovery.read(file) else { return depth > 1 ? skills(in: folder, scope: scope, depth: depth - 1) : [] }
            func filled(_ key: String) -> String? { fm[key].flatMap { $0.isEmpty ? nil : $0 } }
            return [CodexCommands.skill(name: filled("name") ?? folder.lastPathComponent, summary: filled("description"), scope: scope, file: file)]
        }
    }
}
