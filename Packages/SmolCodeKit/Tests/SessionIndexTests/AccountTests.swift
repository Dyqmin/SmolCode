import AppCore
import Foundation
import GRDB
import TestFixtures
import Testing
@testable import SessionIndex

/// Accounts (ADR 0109).
struct AccountTests {
    private func account(of ws: WorkspaceRecord, _ harness: Harness = .claudeCode, in store: SessionIndexStore) throws -> Int64? {
        try store.db.read { try SessionIndexStore.sidebar($0, workspaceId: nil) }.workspaceAccounts[ws.id!]?[harness]
    }

    @Test func migrationMakesTheDefaultAccountAndPutsWorkspacesOnIt() throws {
        let store = try SessionIndexStore()
        let accounts = try store.accounts()
        #expect(accounts.map(\.harness) == Harness.allCases && accounts.allSatisfy { $0.isDefault && $0.name == "Default Account" })
        let ws = try store.createWorkspace(name: "W")
        #expect(try account(of: ws, in: store) == nil)
    }

    @Test func addingKeepsThePathAsPickedAndRefusesDuplicates() throws {
        let store = try SessionIndexStore()
        let work = try store.addAccount(.claudeCode, name: "Work", folder: "/Users/me/.claude-work")
        #expect(work.configDir == "/Users/me/.claude-work")
        #expect(throws: SessionIndexStore.AccountError.folderInUse) { try store.addAccount(.claudeCode, name: "Again", folder: "/Users/me/.claude-work") }
        #expect(throws: SessionIndexStore.AccountError.notAbsolute) { try store.addAccount(.claudeCode, name: "Rel", folder: "claude-work") }
    }

    @Test func removingSendsWorkspacesBackToTheDefaultAccount() throws {
        let store = try SessionIndexStore()
        let work = try store.addAccount(.claudeCode, name: "Work", folder: "/tmp/claude-work")
        let ws = try store.createWorkspace(name: "Client")
        try store.setWorkspaceAccount(ws.id!, to: work.id!)
        #expect(try account(of: ws, in: store) == work.id)
        try store.removeAccount(work.id!)
        #expect(try account(of: ws, in: store) == nil)
        #expect(throws: SessionIndexStore.AccountError.defaultAccount) { try store.removeAccount(store.accounts()[0].id!) }
    }

    @Test func settingAnUnknownAccountChangesNothing() throws {
        let store = try SessionIndexStore()
        let ws = try store.createWorkspace(name: "W")
        try store.setWorkspaceAccount(ws.id!, to: 99)
        #expect(try account(of: ws, in: store) == nil)
    }

    @Test func sidebarListsAccounts() throws {
        let store = try SessionIndexStore()
        try store.addAccount(.claudeCode, name: "Work", folder: "/tmp/claude-work")
        let snap = try store.db.read { try SessionIndexStore.sidebar($0, workspaceId: nil) }
        #expect(snap.accounts.map(\.name) == ["Default Account", "Default Account", "Work"])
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

        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects), ClaudeProjects(second)])
        let cold = try await indexer.scan()
        #expect(try indexer.store.session(SessionID(id)) != nil)
        #expect(cold.added == (try indexer.store.sessions().count))

        try await indexer.filesChanged([folder.appending(path: "\(id).jsonl")])
        await indexer.setSources([ClaudeProjects(copy.projects)])
        let after = try await indexer.scan()
        #expect(after.removed == 1)
        #expect(try indexer.store.session(SessionID(id)) == nil)
    }

    /// Before ADR 0228 a Workspace had one Account, Claude Code's.
    @Test func aWorkspacesAccountBecomesItsClaudeCodeOne() throws {
        let db = try DatabaseQueue()
        try SessionIndexStore.migrator.migrate(db, upTo: "v27-context-fill")
        try db.write { db in
            try db.execute(sql: "INSERT INTO account (id, name, configDir) VALUES (5, 'Work', '/tmp/claude-work')")
            try db.execute(sql: "INSERT INTO workspace (id, name, sortOrder, accountId) VALUES (1, 'A', 0, 5), (2, 'B', 1, 1)")
        }
        try SessionIndexStore.migrator.migrate(db)
        let snap = try db.read { try SessionIndexStore.sidebar($0, workspaceId: nil) }
        #expect(snap.workspaceAccounts == [1: [.claudeCode: 5]])
        #expect(snap.accounts.filter { $0.harness == .claudeCode }.map(\.name) == ["Default Account", "Work"])
        #expect(snap.accounts.filter { $0.harness == .codex }.map(\.isDefault) == [true])
    }

    /// An index from before the app knew a harness: opening it adds the harness's Default Account, once, and leaves the rest.
    @Test func aHarnessNewToTheIndexGetsItsDefaultAccount() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "accounts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "index.sqlite").path
        do {
            let store = try SessionIndexStore(path: path)
            _ = try store.addAccount(.codex, name: "Work", folder: "/tmp/codex-work")
            try store.db.write { try $0.execute(sql: "DELETE FROM account WHERE harness = 'codex' AND configDir IS NULL") }
        }
        let accounts = try SessionIndexStore(path: path).accounts()
        #expect(accounts.filter { $0.harness == .codex }.map(\.name).sorted() == ["Default Account", "Work"])
        #expect(accounts.filter(\.isDefault).map(\.harness).sorted { $0.rawValue < $1.rawValue } == Harness.allCases.sorted { $0.rawValue < $1.rawValue })
        #expect(try SessionIndexStore(path: path).accounts() == accounts)
    }

    @Test func aWorkspaceHasOneAccountPerHarness() throws {
        let store = try SessionIndexStore()
        let ws = try store.createWorkspace(name: "W")
        let claude = try store.addAccount(.claudeCode, name: "Work", folder: "/tmp/claude-work"), codex = try store.addAccount(.codex, name: "Work", folder: "/tmp/codex-work")
        try store.setWorkspaceAccount(ws.id!, to: claude.id!)
        try store.setWorkspaceAccount(ws.id!, to: codex.id!)
        #expect(try account(of: ws, in: store) == claude.id && account(of: ws, .codex, in: store) == codex.id)
        let codexDefault = try #require(try store.accounts().first { $0.harness == .codex && $0.isDefault })
        try store.setWorkspaceAccount(ws.id!, to: codexDefault.id!)
        #expect(try account(of: ws, in: store) == claude.id && account(of: ws, .codex, in: store) == nil)
    }
}
