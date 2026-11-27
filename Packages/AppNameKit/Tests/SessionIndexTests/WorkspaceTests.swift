import AppCore
import Foundation
import GRDB
import TestFixtures
import Testing
@testable import SessionIndex

struct PathNormalizerTests {
    @Test func tmpAndPrivateTmpAreTheSame() {
        #expect(PathNormalizer.normalize("/private/tmp/x/") == PathNormalizer.normalize("/tmp/x"))
        #expect(PathNormalizer.normalize("/no/such/dir/../y") == "/no/such/y")
    }

    @Test func ancestorIsComponentWise() {
        #expect(PathNormalizer.isSameOrAncestor("/a/b", of: "/a/b"))
        #expect(PathNormalizer.isSameOrAncestor("/a/b", of: "/a/b/c"))
        #expect(!PathNormalizer.isSameOrAncestor("/a/b", of: "/a/bc"))
    }
}

struct WorkspaceMatcherTests {
    let repoA = WorkspaceMatcher.Repo(workspaceId: 1, sectionId: 10, path: "/code/repo-a")
    let repoAWeb = WorkspaceMatcher.Repo(workspaceId: 2, sectionId: 20, path: "/code/repo-a/packages/web")

    @Test func longestAncestorWins() {
        let m = WorkspaceMatcher(repos: [repoA, repoAWeb])
        #expect(m.assign(cwd: "/code/repo-a/src") == .section(workspaceId: 1, sectionId: 10))
        #expect(m.assign(cwd: "/code/repo-a/packages/web/src") == .section(workspaceId: 2, sectionId: 20))
    }

    @Test func noMatchIsUnsorted() {
        #expect(WorkspaceMatcher(repos: [repoA]).assign(cwd: "/elsewhere") == .unsorted)
        #expect(WorkspaceMatcher(repos: [repoA]).assign(cwd: nil) == .unsorted)
    }

    @Test func sharedRepoIsAmbiguousSoUnsorted() {
        let other = WorkspaceMatcher.Repo(workspaceId: 3, sectionId: 30, path: "/code/repo-a")
        #expect(WorkspaceMatcher(repos: [repoA, other]).assign(cwd: "/code/repo-a/x") == .unsorted)
    }
}

struct WorkspaceStoreTests {
    private let m = Fixtures.manifest

    private func indexed() async throws -> (ProjectsCopy, SessionIndexer) {
        let copy = try ProjectsCopy()
        let indexer = SessionIndexer(store: try SessionIndexStore(), projectsRoot: copy.projects)
        try await indexer.scan()
        try await indexer.consumeDirty()
        return (copy, indexer)
    }

    @Test func autoAssignmentByCwd() async throws {
        let (_, indexer) = try await indexed()
        let store = indexer.store
        let client = try store.createWorkspace(name: "Client X", repos: [m.cwds["repoA"]!])
        let sections = try store.sections(of: client.id!)
        #expect(sections.map(\.name) == ["repo-a"])

        let basic = try #require(try store.assignment(of: SessionID(m.sessions["basic"]!)))
        #expect(basic.workspaceId == client.id && basic.sectionId == sections[0].id && !basic.manual)
        // repo-b and the scratch folder don't match: Unsorted (no row).
        #expect(try store.assignment(of: SessionID(m.sessions["errors"]!)) == nil)
        #expect(try store.assignment(of: SessionID(m.sessions["unknown"]!)) == nil)
    }

    @Test func customSectionHoldsMovedSessionsUntilDeleted() async throws {
        let (_, indexer) = try await indexed()
        let store = indexer.store
        let client = try store.createWorkspace(name: "Client X", repos: [m.cwds["repoA"]!])
        let repoSection = try #require(try store.sections(of: client.id!).first)
        let review = try store.createSection(named: "To review", in: client.id!)
        #expect(review.kind == .custom && review.repoPath == nil)
        #expect(try store.sections(of: client.id!).map(\.name) == ["repo-a", "To review"])

        let basic = SessionID(m.sessions["basic"]!)
        try store.moveSession(basic, toSection: review.id!)
        // Re-running auto-assignment doesn't undo a drag.
        try store.reassignSessions()
        #expect(try store.assignment(of: basic)?.sectionId == review.id)

        try store.renameSection(review.id!, to: "Review")
        #expect(try store.sections(of: client.id!).last?.name == "Review")

        // Deleting it sends its Sessions back to automatic sorting.
        try store.deleteSection(review.id!)
        let back = try #require(try store.assignment(of: basic))
        #expect(back.sectionId == repoSection.id && !back.manual)
        // A repo Section can't be deleted this way.
        try store.deleteSection(repoSection.id!)
        #expect(try store.sections(of: client.id!).count == 1)
    }

    @Test func relocatedSessionFollowsItsNewCwd() async throws {
        let (_, indexer) = try await indexed()
        let store = indexer.store
        let a = try store.createWorkspace(name: "A", repos: [m.cwds["repoA"]!])
        let b = try store.createWorkspace(name: "B", repos: [m.cwds["repoB"]!])
        // The `relocated` Session started in repo-a/packages/web and moved to repo-b.
        let relocated = try #require(try store.assignment(of: SessionID(m.sessions["relocated"]!)))
        #expect(relocated.workspaceId == b.id)
        #expect(relocated.workspaceId != a.id)
    }

    @Test func manualMoveSticks() async throws {
        let (_, indexer) = try await indexed()
        let store = indexer.store
        let a = try store.createWorkspace(name: "A", repos: [m.cwds["repoA"]!])
        let b = try store.createWorkspace(name: "B", repos: [m.cwds["repoB"]!])
        let id = SessionID(m.sessions["basic"]!)
        let target = try store.sections(of: b.id!)[0]
        try store.moveSession(id, toSection: target.id!)
        try store.reassignSessions()
        try store.addRepo(m.cwds["other"]!, to: a.id!)
        let after = try #require(try store.assignment(of: id))
        #expect(after.manual && after.sectionId == target.id)

        try store.resetAssignment(id)
        #expect(try store.assignment(of: id)?.workspaceId == a.id)
    }

    @Test func ambiguousRepoGoesToUnsorted() async throws {
        let (_, indexer) = try await indexed()
        let store = indexer.store
        try store.createWorkspace(name: "A", repos: [m.cwds["repoA"]!])
        try store.createWorkspace(name: "B", repos: [m.cwds["repoA"]!])
        #expect(try store.assignment(of: SessionID(m.sessions["basic"]!)) == nil)
    }

    @Test func removingARepoUnassigns() async throws {
        let (_, indexer) = try await indexed()
        let store = indexer.store
        let a = try store.createWorkspace(name: "A", repos: [m.cwds["repoA"]!])
        try store.removeRepo(m.cwds["repoA"]!, from: a.id!)
        #expect(try store.sections(of: a.id!).isEmpty)
        #expect(try store.assignment(of: SessionID(m.sessions["basic"]!)) == nil)
    }

    @Test func assignmentsSurviveARescanOfTheSession() async throws {
        let (copy, indexer) = try await indexed()
        let store = indexer.store
        let b = try store.createWorkspace(name: "B", repos: [m.cwds["repoB"]!])
        let id = SessionID(m.sessions["errors"]!)
        let target = try store.sections(of: b.id!)[0]
        try store.moveSession(id, toSection: target.id!)
        // Rewrite the file (new inode) → rescan; the manual assignment stays.
        let url = copy.transcript("errors", cwd: "repoB")
        let data = try Data(contentsOf: url)
        try FileManager.default.removeItem(at: url)
        try data.write(to: url)
        try await indexer.filesChanged([url])
        #expect(try store.assignment(of: id)?.manual == true)
    }

    @Test func suggestionsComeFromUnsortedCwds() async throws {
        let (_, indexer) = try await indexed()
        let suggestions = try indexer.store.suggestedRepos()
        #expect(suggestions.contains { $0.path == m.cwds["repoB"] })
    }

    @Test func removedSessionsStayOutOfTheWorkspaceUntilMovedBack() async throws {
        let indexer = SessionIndexer(store: try SessionIndexStore(), projectsRoot: Fixtures.claudeHome.appending(path: "projects"))
        try await indexer.scan()
        let store = indexer.store
        let ws = try store.createWorkspace(name: "Client X", repos: [m.cwds["repoA"]!])
        let id = SessionID(m.sessions["basic"]!)
        let section = try #require(try store.assignment(of: id)).sectionId

        try store.removeSession(id, fromWorkspace: ws.id!)
        #expect(try store.assignment(of: id) == nil)
        try store.reassignSessions()
        #expect(try store.assignment(of: id) == nil)  // auto-assignment doesn't put it back

        try store.moveSession(id, toSection: section)
        #expect(try store.assignment(of: id)?.sectionId == section)
        try store.removeSession(id, fromWorkspace: ws.id!)
        try store.resetAssignment(id)  // "Sort Automatically" clears the removal too
        #expect(try store.assignment(of: id)?.sectionId == section)
    }
}
