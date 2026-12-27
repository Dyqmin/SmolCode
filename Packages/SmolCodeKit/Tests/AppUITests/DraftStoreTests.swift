import AppCore
import Foundation
import Git
import Observation
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

/// New Sessions' choices and their checkout by themselves (ADR 0232). Repos are throwaway ones in the temp folder.
@MainActor
struct DraftStoreTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "drafts-\(UUID().uuidString)")
    private let id = SessionID("draft-session")

    private func make(_ index: SessionIndexStore, _ defaults: UserDefaults = MemoryDefaults()) -> DraftStore {
        DraftStore(store: index, defaults: defaults, scratch: root.appending(path: "Scratch"))
    }

    private func git(_ dir: URL, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir.path] + args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        try #require(p.terminationStatus == 0)
    }

    /// A repo on `main` with a second branch `feature`.
    private func makeRepo(_ name: String = "client-app") throws -> URL {
        let dir = root.appending(path: name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"],
                     ["config", "commit.gpgsign", "false"], ["commit", "-q", "--allow-empty", "-m", "one"], ["branch", "feature"]] { try git(dir, args) }
        return dir
    }

    /// The keys and formats are the ones the app has always used.
    @Test func picksAreKeptForTheNextLaunch() throws {
        let index = try SessionIndexStore(), defaults = MemoryDefaults(), drafts = make(index, defaults)
        let a = try index.createWorkspace(name: "A", repos: ["/code/a"]).id!, b = try index.createWorkspace(name: "B", repos: ["/code/b"]).id!
        drafts.begin(id, folder: nil)
        #expect(drafts.setFolder(URL(fileURLWithPath: "/code/x"), for: id, in: a))
        #expect(drafts.setFolder(URL(fileURLWithPath: "/code/y"), for: id, in: nil))
        #expect(defaults.string(forKey: "lastPickedFolder") == "/code/y")
        #expect(defaults.dictionary(forKey: "lastPickedFolders") as? [String: String] == ["\(a)": "/code/x"])
        #expect(defaults.stringArray(forKey: "recentFolders") == ["/code/y", "/code/x"])

        let next = make(index, defaults)
        #expect(next.preselectedFolder(in: a)?.path == "/code/x")
        #expect(next.preselectedFolder(in: b)?.path == "/code/b")  // the last pick isn't one of its folders
        #expect(next.preselectedFolder(in: nil)?.path == "/code/y")
        #expect(next.folderChoices(in: a) == ["/code/y", "/code/x", "/code/a"])
        _ = next.setFolder(nil, for: id, in: a)
        #expect(defaults.dictionary(forKey: "lastPickedFolders") as? [String: String] == ["\(a)": "/code/x"])  // no draft: nothing picked
        next.begin(id, folder: nil)
        #expect(next.setFolder(nil, for: id, in: a))
        #expect(next.preselectedFolder(in: a) == nil && defaults.stringArray(forKey: "recentFolders")?.count == 2)
    }

    @Test func anotherFolderDropsWhatWasChosenForTheOldOne() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = make(try SessionIndexStore()), repo = try makeRepo()
        drafts.begin(id, folder: repo, section: 7)
        drafts.setBranch("main", worktree: false, for: id)
        #expect(drafts[id]?.branch == nil)  // it's checked out already
        drafts.setTask("Not for a name", for: id)
        #expect(drafts[id]?.task == "")
        drafts.setBranch("feature", worktree: true, for: id)
        drafts.setTask("Fix the login", for: id)
        #expect(drafts[id]?.branch == "feature" && drafts[id]?.task == "Fix the login")
        #expect(drafts.setFolder(root, for: id, in: nil))
        let draft = try #require(drafts[id])
        #expect(draft.repo == nil && draft.branch == nil && !draft.worktree && draft.sectionID == 7)
        #expect(drafts.newSessions[id] == root)
    }

    @Test func aDraftIsCommittedOnce() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = make(try SessionIndexStore())
        drafts.begin(id, folder: nil)
        #expect(drafts.newSessions[id] == nil)
        let cwd = try #require(drafts.commit(id, in: nil)).cwd
        #expect(drafts.isScratchFolder(cwd.path) && FileManager.default.fileExists(atPath: cwd.path))
        #expect(drafts[id] == nil && drafts.newSessions[id] == cwd)
        #expect(drafts.commit(id, in: nil) == nil && !drafts.setFolder(root, for: id, in: nil))
        #expect(drafts.newSessions[id] == cwd)
    }

    /// What shows a draft's choices isn't built again when another Session gets its folder.
    @Test func draftsAndFoldersAreObservedApart() throws {
        final class Flag: @unchecked Sendable { var isSet = false }
        let drafts = make(try SessionIndexStore()), changed = Flag()
        withObservationTracking { _ = drafts[id] } onChange: { changed.isSet = true }
        drafts.place(SessionID("fork"), in: root)
        #expect(!changed.isSet)
        drafts.begin(id, folder: nil)
        #expect(changed.isSet)
    }

    @Test func aRetryDoesNotMakeASecondWorktree() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = make(try SessionIndexStore()), repo = try makeRepo()
        var made: [URL] = []
        let checkout = DraftCheckoutCoordinator(drafts: drafts, foldersInUse: { _ in [] }, worktreeMade: { made.append($0) }, show: { _ in })
        drafts.begin(id, folder: repo)
        drafts.setBranch("feature", worktree: true, for: id)
        try await checkout.checkOut(id)
        try await checkout.checkOut(id)
        #expect(made.count == 1 && drafts[id]?.worktreePath == made.first)
        #expect(drafts.commit(id, in: nil)?.cwd == made.first)
        try await checkout.checkOut(id)  // no draft any more
        #expect(made.count == 1)
    }

    /// "Open Folder…" isn't modal, so another folder can be chosen while git makes the worktree, or right after.
    @Test(arguments: [true, false]) func aWorktreeOfAnotherFolderIsNotTheSessions(whileItIsMade: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = make(try SessionIndexStore()), repo = try makeRepo(), other = root.appending(path: "other")
        let checkout = DraftCheckoutCoordinator(drafts: drafts, foldersInUse: { _ in [] }, worktreeMade: { _ in
            if whileItIsMade { _ = drafts.setFolder(other, for: id, in: nil) }
        }, show: { _ in })
        drafts.begin(id, folder: repo)
        drafts.setBranch("feature", worktree: true, for: id)
        try await checkout.checkOut(id)
        if !whileItIsMade { _ = drafts.setFolder(other, for: id, in: nil) }
        #expect(drafts[id]?.folder == other && drafts[id]?.worktreePath == nil)
        #expect(drafts.commit(id, in: nil)?.cwd == other)
    }

    @Test func aFolderInUseKeepsItsBranch() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = make(try SessionIndexStore()), repo = try makeRepo()
        var inUse = [repo.appending(path: "Sources")], asked: [SessionID] = []
        let checkout = DraftCheckoutCoordinator(drafts: drafts, foldersInUse: { asked.append($0); return inUse }, worktreeMade: { _ in }, show: { _ in })
        drafts.begin(id, folder: repo)
        drafts.setBranch("feature", worktree: false, for: id)
        let refusal = await #expect(throws: DraftCheckoutError.self) { try await checkout.checkOut(id) }
        guard case .busy(branch: "feature", folder: "client-app") = refusal else { Issue.record("\(String(describing: refusal))"); return }
        #expect(asked == [id] && drafts[id]?.repo?.currentBranch == "main")
        // A worktree inside it has its own branch, and a folder that only starts with its name is another.
        inUse = [repo.appending(path: ".claude/worktrees/other"), root.appending(path: "client-app-2")]
        try await checkout.checkOut(id)
        #expect(drafts[id]?.repo?.currentBranch == "feature")
    }
}
