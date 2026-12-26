import AppCore
import Foundation

/// Where a harness's commands are found, by reading files only.
public protocol CommandRoots: Sendable, Equatable {
    /// Every command there, with conflicts resolved (`CommandResolution`), sorted by name.
    func discover() -> [CommandEntry]
    /// The folders whose changes can change that.
    var watchedPaths: [URL] { get }
}

/// Where Claude Code's are. Injectable so tests point it at fixture trees.
public struct DiscoveryRoots: CommandRoots, Hashable {
    /// The CLI's config folder: the Workspace's Account's (ADR 0109), `~/.claude` for the Default Account.
    public var claudeHome: URL
    /// Repos of the active Workspace; each contributes `<repo>/.claude/commands` and `.claude/skills`.
    /// Order matters: on a project-scope name conflict the earlier repo wins.
    public var repos: [URL]

    public init(claudeHome: URL, repos: [URL] = []) {
        self.claudeHome = claudeHome
        self.repos = repos
    }

    public func discover() -> [CommandEntry] { CommandDiscovery.discover(self) }
    public var watchedPaths: [URL] { CommandDiscovery.watchedPaths(self) }

    /// The Account's config folder. An inherited `CLAUDE_CONFIG_DIR` is ignored, as it is for children.
    public static func `default`(config: ClaudeConfigFolder = .default, repos: [URL] = []) -> DiscoveryRoots {
        DiscoveryRoots(claudeHome: config.folder, repos: repos)
    }
}

/// Finds custom commands, skills and plugin commands by reading files only (no process, ADR 0003/0014).
/// Files are opened read-only; nothing is ever written. Rules: docs/architecture/commands.md, "Discovery";
/// facts: docs/architecture/cli-facts.md, "Custom commands, skills, plugins".
public enum CommandDiscovery {
    /// Prefix the CLI gives account-synced skills (`~/.claude/skills/synced`). Seen in CLI 2.1.332.
    public static let syncedSkillNamespace = "anthropic-skills"
    /// Bytes read per file; front matter and the first body line are near the top.
    static let readLimit = 64 * 1024

    /// Every discovered entry, with conflicts resolved (`CommandResolution`), sorted by name.
    public static func discover(_ roots: DiscoveryRoots) -> [CommandEntry] {
        var found: [CommandEntry] = []
        // Project scope first, so that among exact ties the earlier source wins.
        for repo in roots.repos {
            let dot = repo.appending(path: ".claude", directoryHint: .isDirectory)
            found += commands(in: dot.appending(path: "commands"), scope: .project)
            found += skills(in: dot.appending(path: "skills"), scope: .project)
        }
        let home = roots.claudeHome
        found += commands(in: home.appending(path: "commands"), scope: .user)
        found += skills(in: home.appending(path: "skills"), scope: .user)
        for bucket in subfolders(of: home.appending(path: "skills/synced")) {
            found += skills(in: bucket, scope: .user, namespace: syncedSkillNamespace)
        }
        found += installedPlugins(home: home, repos: roots.repos)
        // Synced plugins: layout `plugins/synced/<bucket>/<plugin>/` is assumed, not verified (cli-facts).
        for bucket in subfolders(of: home.appending(path: "plugins/synced")) {
            for plugin in subfolders(of: bucket) {
                found += pluginEntries(at: plugin, fallbackName: plugin.lastPathComponent, scope: .user)
            }
        }
        return CommandResolution.resolve(found)
    }

    /// The folders whose changes can change `discover`'s result.
    public static func watchedPaths(_ roots: DiscoveryRoots) -> [URL] {
        let home = roots.claudeHome
        var paths = [home.appending(path: "commands"), home.appending(path: "skills"),
                     home.appending(path: "plugins/installed_plugins.json"),
                     home.appending(path: "plugins/cache"), home.appending(path: "plugins/synced")]
        for repo in roots.repos {
            paths.append(repo.appending(path: ".claude/commands"))
            paths.append(repo.appending(path: ".claude/skills"))
        }
        return paths
    }

    // MARK: - Sources

    /// `commands/**/*.md`. Subfolders become `:`-separated namespaces (`git/ship.md` → `git:ship`).
    static func commands(in root: URL, scope: CommandScope, namespace: String? = nil,
                         source: CommandSource = .custom) -> [CommandEntry] {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        let base = root.standardizedFileURL.pathComponents
        var result: [CommandEntry] = []
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "md" {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let parts = url.standardizedFileURL.deletingPathExtension().pathComponents.dropFirst(base.count)
            guard !parts.isEmpty else { continue }
            let name = ([namespace].compactMap { $0 } + parts).joined(separator: ":")
            guard let fm = read(url) else { continue }
            result.append(entry(name: name, fm: fm, source: source, scope: scope, url: url))
        }
        return result
    }

    /// `skills/<name>/SKILL.md`, one level only (deeper folders aren't loaded by the CLI). The name is the
    /// folder name, not the front matter `name` (verified, cli-facts).
    static func skills(in root: URL, scope: CommandScope, namespace: String? = nil,
                       source: CommandSource = .skill) -> [CommandEntry] {
        subfolders(of: root).compactMap { folder in
            let file = folder.appending(path: "SKILL.md")
            guard let fm = read(file) else { return nil }
            let name = [namespace, folder.lastPathComponent].compactMap { $0 }.joined(separator: ":")
            return entry(name: name, fm: fm, source: source, scope: scope, url: file)
        }
    }

    /// Plugins from `installed_plugins.json`: only each entry's `installPath`, never other cached versions.
    static func installedPlugins(home: URL, repos: [URL]) -> [CommandEntry] {
        let file = home.appending(path: "plugins/installed_plugins.json")
        guard let data = readData(file, limit: 4 * 1024 * 1024),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let plugins = json["plugins"] as? [String: Any] else { return [] }
        let repoPaths = Set(repos.map { $0.standardizedFileURL.path })
        var result: [CommandEntry] = []
        for key in plugins.keys.sorted() {
            let installs = (plugins[key] as? [[String: Any]]) ?? []
            for install in installs {
                guard let path = install["installPath"] as? String, !path.isEmpty else { continue }
                // A project-scoped install only applies to its own project.
                if let project = install["projectPath"] as? String,
                   !repoPaths.contains(URL(fileURLWithPath: project).standardizedFileURL.path) { continue }
                let scope: CommandScope = (install["scope"] as? String ?? "user") == "user" ? .user : .project
                let fallback = String(key.split(separator: "@", maxSplits: 1).first ?? Substring(key))
                result += pluginEntries(at: URL(fileURLWithPath: path, isDirectory: true),
                                        fallbackName: fallback, scope: scope)
            }
        }
        return result
    }

    /// A plugin folder's `commands/` and `skills/`, namespaced by the manifest `name` (or `fallbackName`).
    static func pluginEntries(at root: URL, fallbackName: String, scope: CommandScope) -> [CommandEntry] {
        var name = fallbackName
        if let data = readData(root.appending(path: ".claude-plugin/plugin.json"), limit: 1024 * 1024),
           let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let declared = manifest["name"] as? String, !declared.isEmpty {
            name = declared
        }
        return commands(in: root.appending(path: "commands"), scope: scope, namespace: name, source: .plugin)
            + skills(in: root.appending(path: "skills"), scope: scope, namespace: name, source: .plugin)
    }

    // MARK: - Helpers

    static func entry(name: String, fm: FrontMatter, source: CommandSource, scope: CommandScope, url: URL) -> CommandEntry {
        let description = fm["description"].flatMap { $0.isEmpty ? nil : $0 } ?? fm.firstBodyLine
        let hint = fm["argument-hint"].flatMap { $0.isEmpty ? nil : $0 }
        return CommandEntry(
            name: name, summary: description, argumentHint: hint, source: source, scope: scope,
            handler: .prompt("/" + name),
            userInvocable: fm.bool("user-invocable") ?? true,
            modelInvocable: !(fm.bool("disable-model-invocation") ?? false),
            fileURL: url)
    }

    static func subfolders(of root: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return items
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func read(_ url: URL) -> FrontMatter? {
        guard let data = readData(url, limit: readLimit) else { return nil }
        return FrontMatter.parse(String(decoding: data, as: UTF8.self))
    }

    /// Opens read-only and reads at most `limit` bytes.
    static func readData(_ url: URL, limit: Int) -> Data? {
        guard !Task.isCancelled else { return nil }  // the rest of a cancelled scan costs no file reads
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: limit) ?? Data()
    }
}
