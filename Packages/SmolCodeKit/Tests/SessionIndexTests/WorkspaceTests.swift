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

struct WorkspaceStoreTests {
    private let m = Fixtures.manifest

    private func indexed() async throws -> (ProjectsCopy, SessionIndexer) {
        let copy = try ProjectsCopy()
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        try await indexer.consumeDirty()
        return (copy, indexer)
    }

    @Test func aFolderBringsNoSessions() async throws {
        let (_, indexer) = try await indexed()
        let store = indexer.store
        let client = try store.createWorkspace(name: "Client X", repos: [m.cwds["repoA"]!])
        #expect(try store.sections(of: client.id!).map(\.name) == ["repo-a"])
        // ADR 0049: Sessions from the folder stay Unsorted until they're imported.
        #expect(try store.assignment(of: SessionID(m.sessions["basic"]!)) == nil)
        let snapshot = try await store.db.read { try SessionIndexStore.sidebar($0, workspaceId: client.id) }
        #expect(snapshot.sections.allSatisfy { $0.sessions.isEmpty })
    }

    /// A name given in the app (ADR 0187) shows in the sidebar and Session search, outlives the row, and goes when cleared.
    @Test func aSessionKeepsTheNameGivenInTheApp() async throws {
        let (_, indexer) = try await indexed()
        let store = indexer.store
        let ws = try store.createWorkspace(name: "Client X", repos: [m.cwds["repoA"]!])
        let id = SessionID(m.sessions["basic"]!)
        try store.moveSession(id, toSection: try #require(try store.sections(of: ws.id!).first?.id))
        func shown() throws -> [String?] {
            try store.db.read { db in
                let sidebar = try SessionIndexStore.sidebar(db, workspaceId: ws.id)
                return [sidebar.sections.flatMap(\.sessions).first { $0.sessionID == id }?.displayName,
                        try SessionIndexStore.searchableSessions(db).first { $0.id == id.rawValue }?.summary.displayName]
            }
        }
        let original = try #require(try shown().first ?? nil)
        try store.renameSession(id, to: "  Checkout bug ")
        #expect(try shown() == ["Checkout bug", "Checkout bug"])

        var record = try #require(try store.session(id))
        record.title = "Claude's title"
        try await store.db.write { [record] in try record.update($0) }  // the indexer's write
        #expect(try shown() == ["Checkout bug", "Checkout bug"])
        record.title = original
        try await store.db.write { [record] in try record.update($0) }

        try store.renameSession(id, to: " ")
        #expect(try shown() == [original, original])
    }

    @Test func customSectionHoldsMovedSessionsUntilDeleted() async throws {
        let (_, indexer) = try await indexed()
        let store = indexer.store
        let client = try store.createWorkspace(name: "Client X", repos: [m.cwds["repoA"]!])
        let review = try store.createSection(named: "To review", in: client.id!)
        #expect(review.kind == .custom && review.repoPath == nil)
        #expect(try store.sections(of: client.id!).map(\.name) == ["repo-a", "To review"])

        let basic = SessionID(m.sessions["basic"]!)
        try store.moveSession(basic, toSection: review.id!)
        #expect(try store.assignment(of: basic)?.sectionId == review.id)
        try store.renameSection(review.id!, to: "Review")
        #expect(try store.sections(of: client.id!).last?.name == "Review")

        // Deleting it takes its Sessions out of the Workspace.
        try store.deleteSection(review.id!)
        #expect(try store.assignment(of: basic) == nil)
        #expect(try store.sections(of: client.id!).map(\.name) == ["repo-a"])
    }

    @Test func deletingARepoSectionTakesItsFolderAndSessions() async throws {
        let (_, indexer) = try await indexed()
        let store = indexer.store
        let a = try store.createWorkspace(name: "A", repos: [m.cwds["repoA"]!, m.cwds["repoB"]!])
        let sections = try store.sections(of: a.id!)
        let repoA = try #require(sections.first { $0.repoPath == PathNormalizer.normalize(m.cwds["repoA"]!) })
        let basic = SessionID(m.sessions["basic"]!)
        try store.moveSession(basic, toSection: repoA.id!)

        try store.deleteSection(repoA.id!)
        #expect(try store.assignment(of: basic) == nil)
        #expect(try store.repos(of: a.id!) == [PathNormalizer.normalize(m.cwds["repoB"]!)])
        #expect(try store.sections(of: a.id!).count == 1)
    }

    @Test func removingARepoUnassigns() async throws {
        let (_, indexer) = try await indexed()
        let store = indexer.store
        let a = try store.createWorkspace(name: "A", repos: [m.cwds["repoA"]!])
        let basic = SessionID(m.sessions["basic"]!)
        try store.moveSession(basic, toSection: try store.sections(of: a.id!)[0].id!)
        try store.removeRepo(m.cwds["repoA"]!, from: a.id!)
        #expect(try store.sections(of: a.id!).isEmpty)
        #expect(try store.assignment(of: basic) == nil)
    }

    @Test func assignmentsSurviveARescanOfTheSession() async throws {
        let (copy, indexer) = try await indexed()
        let store = indexer.store
        let b = try store.createWorkspace(name: "B", repos: [m.cwds["repoB"]!])
        let id = SessionID(m.sessions["errors"]!)
        let target = try store.sections(of: b.id!)[0]
        try store.moveSession(id, toSection: target.id!)
        // Rewrite the file (new inode) → rescan; the assignment stays.
        let url = copy.transcript("errors", cwd: "repoB")
        let data = try Data(contentsOf: url)
        try FileManager.default.removeItem(at: url)
        try data.write(to: url)
        try await indexer.filesChanged([url])
        #expect(try store.assignment(of: id)?.sectionId == target.id)
    }

    @Test func suggestionsComeFromUnsortedCwds() async throws {
        let (_, indexer) = try await indexed()
        let suggestions = try indexer.store.suggestedRepos()
        #expect(suggestions.contains { $0.path == m.cwds["repoB"] })
    }

    @Test func removedSessionsGoBackToUnsortedUntilImported() async throws {
        let (_, indexer) = try await indexed()
        let store = indexer.store
        let ws = try store.createWorkspace(name: "Client X", repos: [m.cwds["repoA"]!])
        let id = SessionID(m.sessions["basic"]!)
        let section = try store.sections(of: ws.id!)[0].id!
        try store.moveSession(id, toSection: section)

        try store.removeSession(id, fromWorkspace: ws.id!)
        #expect(try store.assignment(of: id) == nil)
        try store.moveSession(id, toSection: section)
        #expect(try store.assignment(of: id)?.sectionId == section)
    }

    /// v11: folder auto-assignments go back to Unsorted; Sessions the app ran headless (`sdk-cli`) and manual
    /// moves stay.
    @Test func membershipMigrationKeepsOnlyChosenSessions() throws {
        let db = try DatabaseQueue()
        try SessionIndexStore.migrator.migrate(db, upTo: "v10-pasted-content")
        try db.write { db in
            try db.execute(sql: "INSERT INTO workspace (id, name) VALUES (1, 'W')")
            try db.execute(sql: "INSERT INTO section (id, workspaceId, name, kind) VALUES (1, 1, 's', 'repo')")
            for (id, entry, manual) in [("auto", "claude-desktop", 0), ("ours", "sdk-cli", 0), ("moved", "cli", 1)] {
                try db.execute(sql: """
                    INSERT INTO session (id, path, encodedFolder, size, inode, mtime, entrypoint) VALUES (?, ?, 'x', 0, 0, 0, ?)
                    """, arguments: [id, "/\(id)", entry])
                try db.execute(sql: "INSERT INTO session_assignment VALUES (?, 1, 1, ?)", arguments: [id, manual])
            }
            try db.execute(sql: "INSERT INTO session_removal VALUES ('x', 1)")
        }
        try SessionIndexStore.migrator.migrate(db)
        let kept = try db.read { try String.fetchAll($0, sql: "SELECT sessionId FROM session_assignment WHERE manual = 1 ORDER BY 1") }
        #expect(kept == ["moved", "ours"])
        #expect(try !db.read { try $0.tableExists("session_removal") })
    }
}
