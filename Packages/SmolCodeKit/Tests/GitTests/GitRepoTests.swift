import Foundation
import Testing
@testable import Git

/// Each test builds a throwaway repo in the temp folder (never the user's repos).
private func makeRepo() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "GitTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"],
                 ["config", "commit.gpgsign", "false"]] {
        try sh(dir, args)
    }
    try "one\n".write(to: dir.appending(path: "a.txt"), atomically: true, encoding: .utf8)
    try sh(dir, ["add", "."]); try sh(dir, ["commit", "-q", "-m", "one"])
    try sh(dir, ["branch", "feature"])
    return dir
}

private func sh(_ dir: URL, _ args: [String]) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", dir.path] + args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try p.run(); p.waitUntilExit()
    #expect(p.terminationStatus == 0, "git \(args)")
}

@Test func findsTheRepoFromASubfolderAndReadsHEAD() throws {
    let dir = try makeRepo()
    let sub = dir.appending(path: "src/deep")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let repo = try #require(GitRepo.find(containing: sub))
    #expect(repo.root.resolvingSymlinksInPath() == dir.resolvingSymlinksInPath())
    #expect(repo.currentBranch == "main")
    #expect(GitRepo.find(containing: URL(fileURLWithPath: "/")) == nil)
}

@Test func listsBranchesAndSwitches() async throws {
    let repo = try #require(GitRepo.find(containing: try makeRepo()))
    #expect(Set(try await repo.branches()) == ["main", "feature"])
    try await repo.switchBranch("feature")
    #expect(repo.currentBranch == "feature")
}

@Test func untrackedFilesDontCountAsChanges() async throws {
    let dir = try makeRepo()
    let repo = try #require(GitRepo.find(containing: dir))
    try "new\n".write(to: dir.appending(path: "untracked.txt"), atomically: true, encoding: .utf8)
    #expect(try await !repo.hasTrackedChanges())
    try "two\n".write(to: dir.appending(path: "a.txt"), atomically: true, encoding: .utf8)
    #expect(try await repo.hasTrackedChanges())
}

@Test func addsAWorktreeOnANewBranchAndReadsItsHEAD() async throws {
    let dir = try makeRepo()
    let repo = try #require(GitRepo.find(containing: dir))
    let path = FileManager.default.temporaryDirectory.appending(path: "GitTests-wt-\(UUID().uuidString)/tree")
    try await repo.addWorktree(at: path, newBranch: "app/abc", from: "feature")
    let tree = try #require(GitRepo.find(containing: path))
    #expect(tree.currentBranch == "app/abc")
    #expect(repo.currentBranch == "main")  // the main folder is untouched
}

@Test func aFailedCommandThrowsGitsMessage() async throws {
    let repo = try #require(GitRepo.find(containing: try makeRepo()))
    await #expect(throws: GitRepo.Failure.self) { try await repo.switchBranch("missing") }
}

@Test func listsTheAppsWorktreesWithTheirStateAndRemovesThem() async throws {
    let dir = try makeRepo()
    let repo = try #require(GitRepo.find(containing: dir))
    let folder = FileManager.default.temporaryDirectory.appending(path: "GitTests-wts-\(UUID().uuidString)")
    try await repo.addWorktree(at: folder.appending(path: "clean"), newBranch: "app/clean", from: "main")
    try await repo.addWorktree(at: folder.appending(path: "work"), newBranch: "app/work", from: "main")
    try FileManager.default.createDirectory(at: folder.appending(path: "orphan"), withIntermediateDirectories: true)

    let list = AppWorktree.list(in: folder)
    #expect(list.map(\.path.lastPathComponent) == ["clean", "work", "orphan"])
    let clean = list[0], work = list[1], orphan = list[2]
    #expect(clean.mainRepo?.resolvingSymlinksInPath() == dir.resolvingSymlinksInPath())
    #expect(clean.branch == "app/clean")
    #expect(orphan.mainRepo == nil)

    // A commit only on app/work, and a changed file.
    let workTree = try #require(GitRepo.find(containing: work.path))
    try "x\n".write(to: work.path.appending(path: "b.txt"), atomically: true, encoding: .utf8)
    try await workTree.git("add", "b.txt"); try await workTree.git("commit", "-q", "-m", "b")
    try "y\n".write(to: work.path.appending(path: "c.txt"), atomically: true, encoding: .utf8)
    #expect(await work.changedFiles() == 1)
    #expect(await work.unmergedCommits() == 1)
    #expect(await clean.changedFiles() == 0)
    #expect(await clean.unmergedCommits() == 0)

    #expect(try await clean.remove(force: false) == false)       // branch merged: deleted too
    await #expect(throws: GitRepo.Failure.self) { try await work.remove(force: false) }  // changes: refused
    #expect(try await work.remove(force: true) == true)          // its commit keeps the branch
    #expect(try await !repo.branches().contains("app/clean"))
    #expect(try await repo.branches().contains("app/work"))
    try await orphan.remove(force: false)
    #expect(AppWorktree.list(in: folder).isEmpty)
}

@Test func worktreeNamesComeFromTheTask() {
    func name(_ task: String) -> String { RepoWorktrees.name(for: task, fallback: "feat/login", suffix: "3f2a1b") }
    #expect(name("Can you please fix the login redirect?") == "fix-login-redirect-3f2a1b")
    #expect(name("Napraw błąd w @src/app/Główny.swift") == "napraw-blad-w-glowny-3f2a1b")
    #expect(name("see https://example.com/a/b, don't break it") == "see-dont-break-3f2a1b")
    #expect(name("  ") == "login-3f2a1b")
    #expect(name(String(repeating: "x", count: 200)) == String(repeating: "x", count: 32) + "-3f2a1b")
}

@Test func worktreePathsAreRecognizedAtAnyDepth() {
    #expect(RepoWorktrees.contains(".claude/worktrees") && RepoWorktrees.contains("sub/.claude/worktrees/a/b"))
    #expect(!RepoWorktrees.contains(".claude/worktrees-old") && !RepoWorktrees.contains("x.claude/worktrees/a"))
    #expect(RepoWorktrees.worktree(holding: "/r/.claude/worktrees/a/src") == "/r/.claude/worktrees/a")
    #expect(RepoWorktrees.worktree(holding: "/r/.claude/worktrees") == nil)
}

@Test func worktreesAreExcludedOnceAlsoFromInsideOne() async throws {
    let dir = try makeRepo()
    let repo = try #require(GitRepo.find(containing: dir))
    let file = dir.appending(path: ".git/info/exclude")
    try "*.log".write(to: file, atomically: true, encoding: .utf8)
    let first = try await repo.addWorktree(named: "one", newBranch: "app/one", from: "main")
    // Made from a Session that is in a worktree itself: beside it, not inside it.
    let second = try await #require(GitRepo.find(containing: first)).addWorktree(named: "two", newBranch: "app/two", from: "main")
    #expect(second.deletingLastPathComponent().resolvingSymlinksInPath() == first.deletingLastPathComponent().resolvingSymlinksInPath())
    #expect(try String(contentsOf: file, encoding: .utf8) == "*.log\n.claude/worktrees/\n")
    #expect(try await repo.changes(in: dir).untracked.isEmpty)
}

@Test func createsABranchFromTheDefaultOne() async throws {
    let repo = try #require(GitRepo.find(containing: try makeRepo()))
    try await repo.switchBranch("feature")
    let names = try await repo.branches()
    #expect(repo.defaultBranch(among: names) == "main")
    #expect(repo.defaultBranch(among: ["feature"]) == "feature")
    let origin = repo.root.appending(path: ".git/refs/remotes/origin")
    try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
    try "ref: refs/remotes/origin/feature\n".write(to: origin.appending(path: "HEAD"), atomically: true, encoding: .utf8)
    #expect(repo.defaultBranch(among: names) == "feature")
    try await repo.createBranch("supplier", from: "main")
    #expect(repo.currentBranch == "supplier")
}

@Test func branchNamesAreOnesGitAccepts() {
    #expect(GitRepo.branchName(from: " fix the login ") == "fix-the-login")
    #expect(GitRepo.branchName(from: "fix/ABC-1.2") == "fix/ABC-1.2")
    for bad in ["", "  ", "-x", "a..b", "a~1", "a:b", "a\\b", "/a", "a/", "a//b", "a/.b", "a.lock", "a.", "@", "a@{1}", "HEAD"] {
        #expect(GitRepo.branchName(from: bad) == nil, "\(bad)")
    }
}
