import AppCore
import Foundation
import Git
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

/// A new Session's branch and model (ADR 0060). Repos are throwaway ones in the temp folder; nothing is launched.
@MainActor
struct NewSessionBranchTests {
    private func makeModel() async throws -> (AppModel, URL) {
        let support = FileManager.default.temporaryDirectory.appending(path: "branch-\(UUID().uuidString)")
        let model = try AppModel(paths: AppPaths(claudeProjects: Fixtures.claudeHome.appending(path: "projects"), support: support),
                                 inMemoryIndex: true, defaults: MemoryDefaults())
        await model.indexInBackground()
        return (model, support)
    }

    /// A repo on `main` with a second branch `feature`.
    private func makeRepo(in support: URL) throws -> URL {
        let dir = support.appending(path: "client-app")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"],
                     ["config", "commit.gpgsign", "false"]] { try git(dir, args) }
        try "one\n".write(to: dir.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        try git(dir, ["add", "."]); try git(dir, ["commit", "-q", "-m", "one"]); try git(dir, ["branch", "feature"])
        return dir
    }

    private func git(_ dir: URL, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir.path] + args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
    }

    @Test func aWorktreeLeavesTheFolderAloneAndBecomesTheCwd() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let ws = try model.workspaces.create(name: "W", repos: [])
        model.workspaces.switchTo(ws.id!)
        let repo = try makeRepo(in: support)
        model.startNewSession(folder: repo)
        let id = try #require(model.selectedSessionID)
        #expect(model.drafts[id]?.repo?.currentBranch == "main")

        model.drafts.setBranch("feature", worktree: true, for: id)
        try await model.draftCheckout.checkOut(id)
        model.commitDraft(id)
        let cwd = try #require(model.drafts.newSessions[id])
        // In the repo, named after the branch (nothing was typed), and git doesn't see it (ADR 0204).
        #expect(cwd.deletingLastPathComponent().path == repo.appending(path: ".claude/worktrees").path)
        #expect(cwd.lastPathComponent == "feature-" + id.rawValue.prefix(6).lowercased())
        #expect(try await GitRepo.marks(in: repo, prefix: "").isEmpty)
        let exclude = try String(contentsOf: repo.appending(path: ".git/info/exclude"), encoding: .utf8)
        #expect(exclude.hasSuffix("\n.claude/worktrees/\n"))
        #expect(model.transcript?.fileURL.path.contains(cwd.lastPathComponent) == true)
        let head = try String(contentsOf: repo.appending(path: ".git/HEAD"), encoding: .utf8)
        #expect(head.contains("refs/heads/main"))  // the folder stayed on its branch
        // Filed under the repo's Section, not the worktree's folder.
        let a = try #require(try model.store.assignment(of: id))
        #expect(try model.store.sections(of: a.workspaceId).first { $0.id == a.sectionId }?.name == "client-app")
    }

    @Test func switchingInPlaceIsRefusedWithUncommittedChanges() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let repo = try makeRepo(in: support)
        model.startNewSession(folder: repo)
        let id = try #require(model.selectedSessionID)
        model.drafts.setBranch("feature", worktree: false, for: id)

        try "two\n".write(to: repo.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        await #expect(throws: DraftCheckoutError.self) { try await model.draftCheckout.checkOut(id) }
        #expect(model.drafts[id] != nil)  // still a draft: nothing launched or filed

        try git(repo, ["checkout", "--", "a.txt"])
        try await model.draftCheckout.checkOut(id)
        #expect(model.drafts[id]?.repo?.currentBranch == "feature")
    }

    @Test func aNewBranchIsMadeInTheFolderOrItsWorktree() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let repo = try makeRepo(in: support)
        model.startNewSession(folder: repo)
        let first = try #require(model.selectedSessionID)
        model.drafts.setBranch("supplier", from: "main", worktree: false, for: first)
        model.drafts.setWorktree(true, for: first)
        #expect(model.drafts[first]?.branch == "supplier" && model.drafts[first]?.base == "main")
        try await model.draftCheckout.checkOut(first)
        let tree = try #require(model.drafts[first]?.worktreePath)
        #expect(GitRepo.find(containing: tree)?.currentBranch == "supplier")
        #expect(GitRepo.find(containing: repo)?.currentBranch == "main")
        model.draftCheckout.startEnded(first)

        model.startNewSession(folder: repo)
        let second = try #require(model.selectedSessionID)
        model.drafts.setBranch("orders", from: "feature", worktree: false, for: second)
        try await model.draftCheckout.checkOut(second)
        #expect(GitRepo.find(containing: repo)?.currentBranch == "orders")
        try await model.draftCheckout.checkOut(second)  // a retry makes nothing again
    }

    @Test func theChosenModelIsPassedAndRememberedForTheNextSession() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        model.startNewSession(folder: nil)
        let id = try #require(model.selectedSessionID)
        await model.harnesses.claude.pickModel("opus", for: id)
        model.commitDraft(id)
        #expect(model.harnesses.claude.launchArguments(for: id, terminal: false).starts(with: ["--model", "opus"]))

        model.startNewSession(folder: nil)
        let next = try #require(model.selectedSessionID)
        #expect(model.harnesses.claude.draftModels[next] == "opus")
        await model.harnesses.claude.pickModel("default", for: next)
        #expect(model.harnesses.claude.draftModels[next] == nil)
        model.harnesses.claude.storeSessionModel("default", for: id)  // don't leave the test's Session in the real defaults
    }

    @Test func theWorktreesListShowsTheSessionAndRemovesTheWorktree() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let repo = try makeRepo(in: support)
        model.startNewSession(folder: repo)
        let id = try #require(model.selectedSessionID)
        model.drafts.setBranch("main", worktree: true, for: id)
        try await model.draftCheckout.checkOut(id)
        model.commitDraft(id)

        let rows = await model.worktrees.rows()
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row.session == id && !row.running && row.changedFiles == 0 && row.unmergedCommits == 0)
        #expect(model.worktree(at: row.worktree.path.path)?.branch == row.worktree.branch)

        #expect(try await model.worktrees.remove(row, force: false) == nil)  // nothing lost: branch deleted too
        #expect(await model.worktrees.rows().isEmpty)
    }

    /// Worktrees made in the app's support folder before ADR 0204 stay listed beside the new ones; ones other apps made
    /// in `.claude/worktrees` aren't.
    @Test func listsOldWorktreesButNotOtherApps() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let repo = try makeRepo(in: support)
        let old = model.paths.worktrees.appending(path: "client-app-1234abcd")
        try git(repo, ["worktree", "add", "-q", "-b", "app/old", old.path, "main"])
        try git(repo, ["worktree", "add", "-q", "-b", "claude/other", repo.path + "/.claude/worktrees/other", "main"])
        model.startNewSession(folder: repo)
        let id = try #require(model.selectedSessionID)
        model.drafts.setBranch("main", worktree: true, for: id)
        try await model.draftCheckout.checkOut(id)
        let made = try #require(model.drafts[id]?.worktreePath)
        #expect(await model.worktrees.rows().map(\.worktree.path.lastPathComponent) == [old.lastPathComponent, made.lastPathComponent])
        #expect(model.worktree(at: repo.path + "/.claude/worktrees/other/src")?.branch == "claude/other")
        #expect(model.worktree(at: repo.path) == nil)
    }
}
