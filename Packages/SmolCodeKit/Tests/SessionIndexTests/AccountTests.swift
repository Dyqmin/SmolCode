import AppCore
import Foundation
import GRDB
import TestFixtures
import Testing
@testable import SessionIndex

/// Accounts (ADR 0109).
struct AccountTests {
    @Test func migrationMakesTheDefaultAccountAndPutsWorkspacesOnIt() throws {
        let store = try SessionIndexStore()
        let accounts = try store.accounts()
        #expect(accounts.count == 1)
        #expect(accounts[0].id == AccountRecord.defaultID && accounts[0].name == "Default Account" && accounts[0].configDir == nil)
        let ws = try store.createWorkspace(name: "W")
        let stored = try store.db.read { try WorkspaceRecord.fetchOne($0, key: ws.id!) }
        #expect(stored?.accountId == AccountRecord.defaultID)
    }

    @Test func addingKeepsThePathAsPickedAndRefusesDuplicates() throws {
        let store = try SessionIndexStore()
        let work = try store.addAccount(name: "Work", folder: "/Users/me/.claude-work")
        #expect(work.configDir == "/Users/me/.claude-work")
        #expect(throws: SessionIndexStore.AccountError.folderInUse) { try store.addAccount(name: "Again", folder: "/Users/me/.claude-work") }
        #expect(throws: SessionIndexStore.AccountError.notAbsolute) { try store.addAccount(name: "Rel", folder: "claude-work") }
    }

    @Test func removingSendsWorkspacesBackToTheDefaultAccount() throws {
        let store = try SessionIndexStore()
        let work = try store.addAccount(name: "Work", folder: "/tmp/claude-work")
        let ws = try store.createWorkspace(name: "Client")
        try store.setWorkspaceAccount(ws.id!, to: work.id!)
        #expect(try store.db.read { try WorkspaceRecord.fetchOne($0, key: ws.id!) }?.accountId == work.id)
        try store.removeAccount(work.id!)
        #expect(try store.db.read { try WorkspaceRecord.fetchOne($0, key: ws.id!) }?.accountId == AccountRecord.defaultID)
        #expect(throws: SessionIndexStore.AccountError.defaultAccount) { try store.removeAccount(AccountRecord.defaultID) }
    }

    @Test func settingAnUnknownAccountChangesNothing() throws {
        let store = try SessionIndexStore()
        let ws = try store.createWorkspace(name: "W")
        try store.setWorkspaceAccount(ws.id!, to: 99)
        #expect(try store.db.read { try WorkspaceRecord.fetchOne($0, key: ws.id!) }?.accountId == AccountRecord.defaultID)
    }

    @Test func sidebarListsAccounts() throws {
        let store = try SessionIndexStore()
        try store.addAccount(name: "Work", folder: "/tmp/claude-work")
        let snap = try store.db.read { try SessionIndexStore.sidebar($0, workspaceId: nil) }
        #expect(snap.accounts.map(\.name) == ["Default Account", "Work"])
    }

    /// Two Accounts' `projects` folders are indexed together; dropping one drops its Sessions.
    @Test func indexerReadsEveryAccountsProjectsFolder() async throws {
        let copy = try ProjectsCopy()
        let second = copy.root.appending(path: "work/projects")
        let folder = second.appending(path: "-tmp-work")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = "11111111-2222-3333-4444-555555555555"
        let line = #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"u1","timestamp":"2026-12-03T10:00:00.000Z","cwd":"/tmp/work","sessionId":"\#(id)","message":{"role":"user","content":"hello"}}"#
        try Data((line + "\n").utf8).write(to: folder.appending(path: "\(id).jsonl"))

        let indexer = SessionIndexer(store: try SessionIndexStore(), projectsRoots: [copy.projects, second])
        let cold = try await indexer.scan()
        #expect(try indexer.store.session(SessionID(id)) != nil)
        #expect(cold.added == (try indexer.store.sessions().count))

        try await indexer.filesChanged([folder.appending(path: "\(id).jsonl")])
        await indexer.setProjectsRoots([copy.projects])
        let after = try await indexer.scan()
        #expect(after.removed == 1)
        #expect(try indexer.store.session(SessionID(id)) == nil)
    }
}
