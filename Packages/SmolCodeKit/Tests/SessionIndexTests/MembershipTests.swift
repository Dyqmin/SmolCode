import AppCore
import Foundation
import GRDB
import Testing
@testable import SessionIndex

/// Membership rules (ADR 0128): what the `folders` rule adds, and how assignments and removals win over it.
struct MembershipTests {
    private func store(_ sessions: [(id: String, cwd: String, entrypoint: String)]) throws -> SessionIndexStore {
        let store = try SessionIndexStore()
        try store.db.write { db in
            for (i, s) in sessions.enumerated() {
                try db.execute(sql: """
                    INSERT INTO session (id, path, cwd, encodedFolder, size, inode, mtime, entrypoint, lastActivityAt)
                    VALUES (?, ?, ?, 'x', 0, 0, 0, ?, ?)
                    """, arguments: [s.id, "/p/\(s.id).jsonl", s.cwd, s.entrypoint, Date(timeIntervalSince1970: Double(i))])
            }
        }
        return store
    }

    private func sidebar(_ store: SessionIndexStore, _ ws: Int64) throws -> SidebarSnapshot {
        try store.db.read { try SessionIndexStore.sidebar($0, workspaceId: ws) }
    }

    @Test func chosenAddsNothingFoldersAddsSessionsInRepoFolders() throws {
        let store = try store([("desk", "/code/a", "claude-desktop"), ("term", "/code/a/web", "cli"),
                               ("script", "/code/a", "sdk-cli"), ("near", "/code/ab", "cli"), ("other", "/elsewhere", "cli")])
        let ws = try store.createWorkspace(name: "W", repos: ["/code/a"]).id!
        #expect(try sidebar(store, ws).sections[0].sessions.isEmpty)
        #expect(try sidebar(store, ws).unsortedCount == 5)

        try store.setMembership(.folders, of: ws)
        let snap = try sidebar(store, ws)
        #expect(Set(snap.sections[0].sessions.map(\.id)) == ["desk", "term"])
        #expect(snap.sessionCounts[ws] == 2)
        #expect(snap.folderCounts[ws] == 1)
        #expect(snap.unsortedCount == 3)
        #expect(try store.assignment(of: SessionID("desk"))?.manual == false)
        let searchable = try store.db.read { try SessionIndexStore.searchableSessions($0) }
        #expect(searchable.first { $0.id == "term" }?.workspaceId == ws)
        #expect(searchable.first { $0.id == "script" }?.workspaceId == nil)

        // Off again: nothing was stored.
        try store.setMembership(.chosen, of: ws)
        #expect(try sidebar(store, ws).sections[0].sessions.isEmpty)
    }

    @Test func aMovedSectionTakesTheOthersPlace() throws {
        let store = try SessionIndexStore()
        let ws = try store.createWorkspace(name: "W", repos: ["/code/a", "/code/b", "/code/c", "/code/d"]).id!
        func names() throws -> [String] { try store.sections(of: ws).map(\.name) }
        let ids = try store.sections(of: ws).map { $0.id! }
        #expect(try names() == ["a", "b", "c", "d"])
        try store.moveSection(ids[0], toPlaceOf: ids[2])  // down: after it
        #expect(try names() == ["b", "c", "a", "d"])
        try store.moveSection(ids[3], toPlaceOf: ids[1])  // up: before it
        #expect(try names() == ["d", "b", "c", "a"])
        try store.moveSection(ids[1], toPlaceOf: ids[1])
        #expect(try names() == ["d", "b", "c", "a"])
        // A folder added later still goes last.
        try store.addRepo("/code/e", to: ws)
        #expect(try names() == ["d", "b", "c", "a", "e"])
    }

    @Test func removingExcludesAndMovingWins() throws {
        let store = try store([("desk", "/code/a", "claude-desktop")])
        let ws = try store.createWorkspace(name: "W", repos: ["/code/a"]).id!
        try store.setMembership(.folders, of: ws)
        let id = SessionID("desk")

        try store.removeSession(id, fromWorkspace: ws)
        #expect(try store.assignment(of: id) == nil)
        #expect(try sidebar(store, ws).unsortedCount == 1)

        let custom = try store.createSection(named: "Review", in: ws).id!
        try store.moveSession(id, toSection: custom)
        let moved = try #require(try store.assignment(of: id))
        #expect(moved.sectionId == custom && moved.manual)
        // Removing a manual one in a syncing Workspace doesn't let the rule bring it back.
        try store.removeSession(id, fromWorkspace: ws)
        #expect(try store.assignment(of: id) == nil)
    }

    @Test func deepestFolderThenFirstWorkspaceWins() throws {
        let store = try store([("deep", "/code/a/web/src", "cli"), ("top", "/code/a/x", "cli")])
        let first = try store.createWorkspace(name: "First", repos: ["/code/a"]).id!
        let second = try store.createWorkspace(name: "Second", repos: ["/code/a", "/code/a/web"]).id!
        try store.setMembership(.folders, of: first)
        try store.setMembership(.folders, of: second)
        #expect(try store.assignment(of: SessionID("deep"))?.workspaceId == second)
        #expect(try store.assignment(of: SessionID("top"))?.workspaceId == first)
        let webSection = try store.sections(of: second).first { $0.repoPath == "/code/a/web" }!.id
        #expect(try store.assignment(of: SessionID("deep"))?.sectionId == webSection)

        // Removing a repo takes its Sessions with it; they fall back to the next match.
        try store.removeRepo("/code/a/web", from: second)
        #expect(try store.assignment(of: SessionID("deep"))?.workspaceId == first)
    }

    @Test func unknownRuleReadsAsChosen() {
        #expect(MembershipRule.named("from-the-future") == .chosen)
    }
}
