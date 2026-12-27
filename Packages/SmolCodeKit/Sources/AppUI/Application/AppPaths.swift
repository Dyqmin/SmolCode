import AppCore
import Foundation

/// Where the app's own data lives. Nothing here is under `~/.claude`.
public struct AppPaths: Sendable {
    public var claudeProjects: URL
    public var support: URL
    /// Codex's folder (`$CODEX_HOME`, `~/.codex`), read for its Sessions and never written. Nil: no Codex (tests, fixtures).
    public var codexHome: URL? = nil

    public init(claudeProjects: URL, support: URL, codexHome: URL? = nil) {
        self.claudeProjects = claudeProjects
        self.support = support
        self.codexHome = codexHome
    }

    public var indexDatabase: URL { support.appending(path: "index.sqlite") }
    public var layouts: URL { support.appending(path: "Layouts") }
    /// The user's theme presets (ADR 0089).
    public var themes: URL { support.appending(path: "Themes") }
    /// Working folders of No-folder Sessions, one per Session (ADR 0047).
    public var scratch: URL { support.appending(path: "Scratch") }
    /// Downloaded speech models (ADR 0062).
    public var models: URL { support.appending(path: "Models") }
    /// Where new Sessions' worktrees were made before ADR 0204; still listed, nothing new goes there.
    public var worktrees: URL { support.appending(path: "Worktrees") }
    /// The CLI's own config file (`~/.claude.json`), read for MCP server definitions. Never written.
    public var claudeJSON: URL {
        claudeProjects.deletingLastPathComponent().deletingLastPathComponent().appending(path: ".claude.json")
    }
    /// Always in the standard support folder, even for test paths: the audit is machine-wide (by Marker),
    /// so every copy of the app, tests included, competes for the same lock.
    public var instanceLock: URL { AppPaths.standardSupport.appending(path: "instance.lock") }

    static var standardSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: AppIdentity.supportFolderName)
    }

    public static var standard: AppPaths {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let codex = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        return AppPaths(claudeProjects: home.appending(path: ".claude/projects"), support: standardSupport,
                        codexHome: codex ?? home.appending(path: ".codex"))
    }

    /// The standard paths, unless launched with `-claudeProjectsPath DIR` and `-supportPath DIR` (design work
    /// and screenshots on synthetic Sessions from `scripts/make-fixtures --showcase`).
    public static var launch: AppPaths {
        var paths = standard
        let d = UserDefaults.standard
        if let p = d.string(forKey: "claudeProjectsPath") {
            paths.claudeProjects = URL(fileURLWithPath: p)
            paths.codexHome = nil  // synthetic Sessions only; `-codexHomePath DIR` adds Codex's
        }
        if let p = d.string(forKey: "codexHomePath") { paths.codexHome = URL(fileURLWithPath: p) }
        if let p = d.string(forKey: "supportPath") { paths.support = URL(fileURLWithPath: p) }
        return paths
    }
}
