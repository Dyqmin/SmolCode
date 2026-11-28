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
