import Foundation
import Synchronization
import Testing
import TestFixtures
@testable import CommandSystem

// MARK: - Helpers

/// A temp copy of the fixture claude-home and repo-a, with `<HOME>` in `installed_plugins.json` replaced
/// by the copy's claude-home (the generator writes `'<HOME>/' + 'plugins/cache/…'`).
struct FixtureCopy {
    let root: URL
    var claudeHome: URL { root.appending(path: "claude-home") }
    var repoA: URL { root.appending(path: "repos/repo-a") }
    var roots: DiscoveryRoots { DiscoveryRoots(claudeHome: claudeHome, repos: [repoA]) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "CommandSystemTests-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "repos"), withIntermediateDirectories: true)
        try fm.copyItem(at: Fixtures.claudeHome, to: claudeHome)
        try fm.copyItem(at: Fixtures.repos.appending(path: "repo-a"), to: repoA)
        let plugins = claudeHome.appending(path: "plugins/installed_plugins.json")
        let text = try String(contentsOf: plugins, encoding: .utf8)
            .replacingOccurrences(of: "<HOME>", with: claudeHome.path)
        try text.write(to: plugins, atomically: true, encoding: .utf8)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func write(_ text: String, to relative: String, in base: URL) throws {
        let url = base.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

func discoverFixtures() throws -> [String: CommandEntry] {
    let copy = try FixtureCopy()
    defer { copy.remove() }
    let entries = CommandDiscovery.discover(copy.roots)
    #expect(Set(entries.map(\.name)).count == entries.count, "file-based names are unique after resolution")
    return Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
}

// MARK: - Sources

@Test func findsEverySource() throws {
    let found = try discoverFixtures()
    #expect(found["review-feedback"]?.source == .custom)
    #expect(found["review-feedback"]?.scope == .user)
    #expect(found["zebra-skill"]?.source == .skill)
    #expect(found["release"]?.scope == .project)
    #expect(found["deploy-check"]?.source == .skill)
    #expect(found["deploy-check"]?.scope == .project)
    #expect(found["linter:lint"]?.source == .plugin)
    #expect(found["linter:fix-lint"]?.source == .plugin)
    #expect(found["anthropic-skills:synced-skill"]?.source == .skill)
    #expect(found["helper:assist"]?.source == .plugin)
    #expect(found["zebra-skill"]?.handler == .prompt("/zebra-skill"))
    #expect(found["linter:lint"]?.handler == .prompt("/linter:lint"))
}

@Test func subfolderCommandsAreNamespaced() throws {
    let found = try discoverFixtures()
    let ship = try #require(found["git:ship"])
    #expect(ship.summary == "Commit and push")
    #expect(ship.argumentHint == "<message>")
    #expect(found["ship"] == nil)
}

@Test func skillIsNamedByFolderAndNestedSkillsAreIgnored() throws {
    let found = try discoverFixtures()
    #expect(found["folder-name"]?.summary == "Named after its folder.")
    #expect(found["front-matter-name"] == nil)
    #expect(found["nested"] == nil)
    #expect(found["group"] == nil)
    #expect(found["synced"] == nil)
}

// MARK: - Front matter

@Test func frontMatterVariants() throws {
    let found = try discoverFixtures()
    let quoted = try #require(found["quoted"])
    #expect(quoted.summary == "Quoted: with a colon")
    #expect(quoted.argumentHint == "[file]")
    #expect(quoted.modelInvocable == false)
    #expect(found["folded"]?.summary == "Folded over two lines.")
    #expect(found["zebra-skill"]?.argumentHint == "[topic]")
    #expect(found["zebra-skill"]?.modelInvocable == true)
}

@Test func descriptionFallsBackToFirstBodyLine() throws {
    let found = try discoverFixtures()
    #expect(found["review-feedback"]?.summary == "Find the open PR for the current branch using `gh pr view`.")
    #expect(found["no-description"]?.summary == "First body line.")
    #expect(found["no-description"]?.argumentHint == "<x>")
}

@Test func frontMatterParserIsLenient() {
    let fm = FrontMatter.parse("""
    \u{FEFF}---
    name: x
    # a comment
    description: plain value # trailing comment
    tags:
      - a
      - b
    literal: |
      line one
      line two
    single: 'it''s'
    broken line without colon
    user-invocable: No
    ---
    Body
    """)
    #expect(fm["name"] == "x")
    #expect(fm["description"] == "plain value")
    #expect(fm["tags"] == nil)
    #expect(fm["literal"] == "line one\nline two")
    #expect(fm["single"] == "it's")
    #expect(fm.bool("user-invocable") == false)
    #expect(fm.firstBodyLine == "Body")

    let unclosed = FrontMatter.parse("---\ndescription: never closed\n")
    #expect(unclosed.fields.isEmpty)
    #expect(FrontMatter.parse("").firstBodyLine == nil)
}

// MARK: - Visibility, plugins, conflicts

@Test func userInvocableFalseStaysInRegistryButNotInPicker() async throws {
    let found = try discoverFixtures()
    let hidden = try #require(found["hidden-skill"])
    #expect(hidden.userInvocable == false)
    let registry = await CommandRegistry()
    await registry.setEntries(Array(found.values), for: .discovered)
    #expect(await registry.entry(named: "hidden-skill") != nil)
    #expect(await !registry.pickerEntries.contains { $0.name == "hidden-skill" })
    #expect(await registry.pickerEntries.contains { $0.name == "zebra-skill" })
}

@Test func stalePluginVersionIsIgnored() throws {
    let found = try discoverFixtures()
    #expect(found.keys.allSatisfy { !$0.contains("old-lint") })
    #expect(found["linter:lint"]?.fileURL?.path.contains("/1.2.0/") == true)
}

@Test func projectBeatsUser() throws {
    let found = try discoverFixtures()
    let release = try #require(found["release"])
    #expect(release.scope == .project)
    #expect(release.summary == "Cut a release")
}

@Test func skillBeatsCustomCommandOfTheSameName() throws {
    let found = try discoverFixtures()
    #expect(found["zebra-skill"]?.source == .skill)
    #expect(found["zebra-skill"]?.summary == "Probe skill for tests.")
}

@Test func syncedSkillsAreDedupedByName() throws {
    let copy = try FixtureCopy()
    defer { copy.remove() }
    let synced = CommandDiscovery.discover(copy.roots).filter { $0.name == "anthropic-skills:synced-skill" }
    #expect(synced.count == 1)
}

@Test func withoutReposThereIsNoProjectScope() throws {
    let copy = try FixtureCopy()
    defer { copy.remove() }
    let entries = CommandDiscovery.discover(DiscoveryRoots(claudeHome: copy.claudeHome))
    #expect(entries.allSatisfy { $0.scope == .user })
    #expect(entries.first { $0.name == "release" }?.summary == "User-scope release")
}

@Test func missingRootsGiveNothing() {
    let nowhere = FileManager.default.temporaryDirectory.appending(path: "missing-\(UUID().uuidString)")
    #expect(CommandDiscovery.discover(DiscoveryRoots(claudeHome: nowhere, repos: [nowhere])).isEmpty)
}

@Test func discoveryDoesNotWrite() throws {
    let copy = try FixtureCopy()
    defer { copy.remove() }
    func snapshot() -> [String: Date] {
        var result: [String: Date] = [:]
        let e = FileManager.default.enumerator(at: copy.root, includingPropertiesForKeys: [.contentModificationDateKey])
        while let url = e?.nextObject() as? URL {
            result[url.path] = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        return result
    }
    let before = snapshot()
    _ = CommandDiscovery.discover(copy.roots)
    #expect(snapshot() == before)
}

// MARK: - Registry

@MainActor @Test func registryHoldsBuiltInsBesideDiscoveredEntries() throws {
    let registry = CommandRegistry()
    registry.register(CommandEntry(name: "doctor", source: .builtIn, handler: .terminalFallback))
    registry.setEntries([
        CommandEntry(name: "review", source: .builtIn, handler: .terminalFallback),
    ], for: .builtIns)
    registry.setEntries([
        CommandEntry(name: "review", summary: "mine", source: .custom, scope: .user, handler: .prompt("/review")),
    ], for: .discovered)
    #expect(registry.entry(named: "doctor")?.handler == .terminalFallback)
    // Different sources: both listed, with distinct ids.
    let reviews = registry.entries.filter { $0.name == "review" }
    #expect(reviews.count == 2)
    #expect(Set(reviews.map(\.id)).count == 2)
    #expect(registry.entry(named: "review")?.source == .custom)
    // Replacing a layer drops its old entries.
    registry.setEntries([], for: .discovered)
    #expect(registry.entries.filter { $0.name == "review" }.map(\.source) == [.builtIn])
}

// MARK: - Watcher

/// Collects the watcher's callbacks.
final class Received: Sendable {
    private let results = Mutex<[[CommandEntry]]>([])
    func append(_ entries: [CommandEntry]) { results.withLock { $0.append(entries) } }
    var all: [[CommandEntry]] { results.withLock { $0 } }
    func reset() { results.withLock { $0.removeAll() } }

    /// Polls until a result matches, or gives up after `timeout`.
    func wait(timeout: Duration = .seconds(5), for predicate: ([CommandEntry]) -> Bool) async throws -> [CommandEntry]? {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let match = all.first(where: predicate) { return match }
            try await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
}

@Test func watcherRefreshesOnChangesInWatchedFolders() async throws {
    let copy = try FixtureCopy()
    defer { copy.remove() }
    let received = Received()
    let watcher = CommandDiscoveryWatcher(roots: copy.roots, latency: 0.05) { received.append($0) }
    watcher.start()
    defer { watcher.stop() }
    try await Task.sleep(for: .milliseconds(300))

    // A new project command in a folder that didn't exist yet.
    try copy.write("---\ndescription: Fresh\n---\nBody.\n", to: ".claude/commands/new/fresh.md", in: copy.repoA)
    let result = try await received.wait { $0.contains { $0.name == "new:fresh" } }
    #expect(result?.first { $0.name == "new:fresh" }?.summary == "Fresh")

    // A new user skill.
    try copy.write("---\ndescription: Later\n---\nBody.\n", to: "skills/later/SKILL.md", in: copy.claudeHome)
    #expect(try await received.wait { $0.contains { $0.name == "later" } } != nil)
}

@Test func watcherSeesAClaudeFolderCreatedLater() async throws {
    let copy = try FixtureCopy()
    defer { copy.remove() }
    let bare = copy.root.appending(path: "repos/bare")
    try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
    let received = Received()
    let roots = DiscoveryRoots(claudeHome: copy.claudeHome, repos: [bare])
    let watcher = CommandDiscoveryWatcher(roots: roots, latency: 0.05) { received.append($0) }
    watcher.start()
    defer { watcher.stop() }
    try await Task.sleep(for: .milliseconds(300))

    // The watched `.claude/commands` didn't exist when the watch started (WatchRoot reports it appearing)…
    try copy.write("---\ndescription: First\n---\nBody.\n", to: ".claude/commands/appeared.md", in: bare)
    #expect(try await received.wait { $0.contains { $0.name == "appeared" } } != nil)
    // …and what changes inside it afterwards.
    try copy.write("---\ndescription: Second\n---\nBody.\n", to: ".claude/commands/appeared-too.md", in: bare)
    #expect(try await received.wait { $0.contains { $0.name == "appeared-too" } } != nil)
}

@Test func watcherIgnoresUnrelatedChanges() async throws {
    let copy = try FixtureCopy()
    defer { copy.remove() }
    let received = Received()
    let watcher = CommandDiscoveryWatcher(roots: copy.roots, latency: 0.05) { received.append($0) }
    watcher.start()
    defer { watcher.stop() }
    // FSEvents may still deliver the fixture copy's own events shortly after start.
    try await Task.sleep(for: .milliseconds(700))
    received.reset()

    try copy.write("{}", to: ".claude/settings.local.json", in: copy.repoA)
    try copy.write("x\n", to: "projects/-x/s.jsonl", in: copy.claudeHome)
    try await Task.sleep(for: .seconds(1))
    #expect(received.all.isEmpty)
}

@Test func watcherRelevanceFilter() throws {
    let copy = try FixtureCopy()
    defer { copy.remove() }
    let watcher = CommandDiscoveryWatcher(roots: copy.roots) { _ in }
    let home = CommandDiscoveryWatcher.realPath(copy.claudeHome.path)
    let repo = CommandDiscoveryWatcher.realPath(copy.repoA.path)
    #expect(watcher.isRelevant(home + "/commands/x.md"))
    #expect(watcher.isRelevant(home + "/plugins/installed_plugins.json"))
    #expect(watcher.isRelevant(repo + "/.claude"))
    #expect(!watcher.isRelevant(home + "/plugins/data/x.json"))
    #expect(!watcher.isRelevant(repo + "/.claude/worktrees/a/file.swift"))
}

@Test func watcherSeesTheClaudeFolderRenamed() async throws {
    let copy = try FixtureCopy()
    defer { copy.remove() }
    let received = Received()
    let watcher = CommandDiscoveryWatcher(roots: copy.roots, latency: 0.05) { received.append($0) }
    watcher.start()
    defer { watcher.stop() }
    try await Task.sleep(for: .milliseconds(700))
    received.reset()

    // Nothing inside the watched folders changes, only a folder above them (WatchRoot reports it).
    try FileManager.default.moveItem(at: copy.repoA.appending(path: ".claude"), to: copy.repoA.appending(path: ".claude-old"))
    #expect(try await received.wait { !$0.contains { $0.name == "release" && $0.scope == .project } } != nil)
}

/// Stopped while FSEvents may be running its callback for a renamed folder: it must not use the freed watcher.
@Test func stoppingTheWatcherMidEventIsSafe() async throws {
    let copy = try FixtureCopy()
    defer { copy.remove() }
    let claude = copy.repoA.appending(path: ".claude"), moved = copy.repoA.appending(path: ".claude-old")
    for i in 0..<40 {
        let watcher = CommandDiscoveryWatcher(roots: copy.roots, latency: 0) { _ in }
        watcher.start()
        try await Task.sleep(for: .milliseconds(20))
        try FileManager.default.moveItem(at: i.isMultiple(of: 2) ? claude : moved, to: i.isMultiple(of: 2) ? moved : claude)
        try await Task.sleep(for: .milliseconds(Double(i % 8)))
        watcher.stop()
    }
}

/// Codex's skills: the front matter's name, folders in folders, and the places it looks in (codex-facts.md).
@Test func codexSkillsAreFoundWhereCodexLooks() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "codex-skills-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    func skill(_ path: String, _ matter: String) throws {
        let folder = root.appending(path: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "---\n\(matter)\n---\nText\n".write(to: folder.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
    }
    try skill(".agents/skills/folder", "name: other-name\ndescription: D")
    try skill(".agents/skills/shared", "description: The user's")
    try skill(".codex/skills/.system/own", "name: own")
    try skill("repo/.agents/skills/group/deep", "name: deep")
    try skill("repo/.codex/skills/shared", "description: The repo's")
    let roots = CodexSkillRoots(home: root.appending(path: ".codex"), repos: [root.appending(path: "repo")])
    let found = roots.discover()
    #expect(found.map(\.name) == ["deep", "other-name", "own", "shared"])
    #expect(found.map(\.scope) == [.project, .user, nil, .project] && found.map(\.invocation) == ["$deep", "$other-name", "$own", "$shared"])
    #expect(found.last?.summary == "The repo's" && roots.watchedPaths.count == 5)
}

/// The owner lets go of the watcher while its callback runs, so the callback has the last reference: it ends there, without a deadlock.
@Test func aWatcherCanEndInItsOwnCallback() async throws {
    let copy = try FixtureCopy()
    defer { copy.remove() }
    final class Box: @unchecked Sendable { var watcher: CommandDiscoveryWatcher? }
    let box = Box(), (calls, call) = AsyncStream.makeStream(of: Void.self)
    weak var ended: CommandDiscoveryWatcher?
    box.watcher = CommandDiscoveryWatcher(roots: copy.roots, latency: 0.05) { _ in
        box.watcher = nil
        call.yield()
    }
    ended = box.watcher
    box.watcher?.start()
    try await Task.sleep(for: .milliseconds(300))
    try copy.write("---\ndescription: New\n---\n", to: "commands/ends.md", in: copy.claudeHome)
    for await _ in calls { break }
    for _ in 0..<200 where ended != nil { try await Task.sleep(for: .milliseconds(5)) }
    #expect(ended == nil)
}
