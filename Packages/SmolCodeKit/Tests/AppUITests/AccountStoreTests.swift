import AppCore
import Foundation
import Layouts
import Runners
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

/// `AccountStore` by itself (ADR 0232), with Codex answering from memory. No process is started and no page opened.
@MainActor
struct AccountStoreTests {
    /// The app around the store, and what the drivers see of it.
    @MainActor private final class App: HarnessContext {
        let root = FileManager.default.temporaryDirectory.appending(path: "account-store-\(UUID().uuidString)").resolvingSymlinksInPath()
        let index: SessionIndexStore, harnesses: HarnessRegistry, usage: UsageStore, workspaces: WorkspaceStore, codex = FakeCodex()
        private(set) var store: AccountStore!
        var running: [SessionID] = [], atWork: Set<SessionID> = [], stopped: [SessionID] = [], pages: [URL] = [], message: String?

        init(environment: [String: String] = [:]) throws {
            for folder in ["codex/sessions", "work/sessions"] {
                try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
            }
            let defaults = MemoryDefaults(), index = try SessionIndexStore()
            self.index = index
            harnesses = HarnessRegistry(defaults: defaults, paths: AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex")),
                                        accounts: try index.accounts(), threads: [:])
            usage = UsageStore(defaults: defaults)
            weak var app: App?
            workspaces = WorkspaceStore(store: index, defaults: defaults, motion: MotionSettings(), pool: { nil }, sidebarChanged: {
                app?.store.forgetStored()
                app?.harnesses.setAccounts($0.accounts)
            }, readFailed: { Issue.record($0) })
            let services = RunnerServices(support: root)
            harnesses.codex.launcher = codex
            store = AccountStore(store: index, workspaces: workspaces, harnesses: harnesses, usage: usage, environment: environment, needs: .init(
                services: { services }, forkParent: { app?.pendingForks[$0]?.from }, sessions: { app?.running ?? [] },
                stopIdleProcess: {
                    guard app?.atWork.contains($0) == false else { return false }
                    app?.stopped.append($0)
                    return true
                }, show: { app?.message = $0 }))
            app = self
            store.openPage = { app?.pages.append($0) }
            harnesses.attach(to: self)
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        /// A second Codex Account, picked by a new Workspace that's shown.
        func onWork() throws -> AccountRecord {
            let account = try store.add(.codex, name: "Work", folder: root.appending(path: "work").path)
            _ = try workspaces.create(name: "W", repos: [], accounts: [account.id!])
            return account
        }
        func write(_ id: SessionID, in folder: String) throws {
            try index.db.write { db in
                try db.execute(sql: """
                    INSERT OR REPLACE INTO session (id, path, encodedFolder, size, inode, mtime, readOffset, lastSeenOffset, dirty, relocated, harness)
                    VALUES (?, ?, 'x', 0, 0, 0, 0, 0, 0, 0, 'codex')
                    """, arguments: [id.rawValue, root.appending(path: "\(folder)/sessions/\(id.rawValue).jsonl").path])
            }
        }
        func answerLogins() {
            codex.answers.withLock {
                $0["account/login/start"] = #"{"type":"chatgpt","loginId":"L","authUrl":"https://auth.example.com/x"}"#
                $0["account/login/cancel"] = #"{"status":"canceled"}"#
                $0["getAuthStatus"] = #"{"authMethod":"chatgpt","authToken":null,"requiresOpenaiAuth":true}"#
                $0["account/read"] = #"{"account":{"type":"chatgpt","email":"a@example.com","planType":"plus","workspaceName":null}}"#
            }
        }
        func endLogin(_ helper: SessionID, success: Bool = true) {
            codex.connection(helper)?.emit(#"{"method":"account/login/completed","params":{"loginId":"L","success":\#(success),"error":\#(success ? "null" : "\"Not completed\"")}}"#)
        }

        // What the drivers may ask
        var runtimes: [SessionID: SessionRuntime] = [:]
        var pendingForks: [SessionID: PendingFork] = [:]
        var pendingRewinds: [SessionID: AppModel.PendingRewind] = [:]
        var selectedSessionID: SessionID?
        var selectedSession: SessionRecord?
        var checksFolder: URL { root.appending(path: "UsageCheck") }
        func isDraft(_ id: SessionID) -> Bool { false }
        func isTurnLive(_ id: SessionID) -> Bool { false }
        func record(of id: SessionID) -> SessionRecord? { (try? index.session(id)) ?? nil }
        func transcriptExists(_ id: SessionID) -> Bool { false }
        func account(of id: SessionID) -> AccountRecord { store.account(of: id) }
        func account(_ key: AccountKey) -> AccountRecord { store.account(key) }
        func appTools(for id: SessionID) -> AppToolRegistry { .standard(nextStep: false) }
        func connectorChoice(for id: SessionID) -> ConnectorChoice { ConnectorChoice(tools: [:]) }
        func claudeJSON(of account: AccountRecord) -> URL { account.config.claudeJSON }
        func handle(_ event: HarnessEvent) {}
    }

    private func eventually(_ what: Comment, _ done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(done(), what)
    }

    /// The Workspace only picks the Account of Sessions made while it's shown.
    @Test func aSessionKeepsTheAccountItWasStartedUnder() throws {
        let app = try App(), a = SessionID("a"), b = SessionID("b"), fork = SessionID("fork"), child = SessionID("child")
        let work = try app.onWork()
        for id in [a, fork, child] { app.harnesses.set(.codex, of: id) }
        app.store.begin(a, with: .codex)
        let current = try #require(app.workspaces.current)
        #expect(app.store.account(of: a) == work && app.store.names(of: current) == "Work")

        _ = try app.workspaces.create(name: "Other", repos: [])
        app.harnesses.set(.codex, of: b)
        app.store.begin(b, with: .codex)
        #expect(app.store.account(of: a) == work && app.store.account(of: b).isDefault)
        app.pendingForks[fork] = PendingFork(from: a)
        app.store.inherit(from: a, to: child)
        #expect(app.store.account(of: fork) == work && app.store.account(of: child) == work)
    }

    /// Once it's written, its file's folder decides; that's read once per sidebar snapshot.
    @Test func anIndexedSessionsAccountIsItsFilesUntilTheIndexIsReadAgain() throws {
        let app = try App(), id = SessionID("a")
        let work = try app.onWork()
        try app.write(id, in: "work")
        #expect(app.store.account(of: id) == work)
        try app.write(id, in: "codex")
        #expect(app.store.account(of: id) == work)
        app.store.forgetStored()
        #expect(app.store.account(of: id).isDefault)
    }

    @Test func theBannerGoesWithALoginOfTheSameAccountOnly() throws {
        let app = try App(), a = SessionID("a"), b = SessionID("b")
        let work = try app.onWork()
        try app.write(a, in: "work")
        try app.write(b, in: "codex")
        app.store.loginRequired(by: a)
        app.store.learn(AccountAuthStatus(loggedIn: true, method: "chatgpt"), from: b)
        #expect(app.store.notLoggedIn == work)
        app.store.learn(AccountAuthStatus(loggedIn: true, method: "chatgpt"), from: a)
        #expect(app.store.notLoggedIn == nil)
    }

    /// A check's answer belongs to the Account it was asked for, whatever is shown by then.
    @Test func aCheckIsFiledUnderTheAccountItBeganWith() async throws {
        let app = try App()
        app.answerLogins()
        let work = try app.onWork(), other = app.store.account(AccountKey(.codex))
        let check = Task { await app.store.checkStatus(of: work) }
        try await eventually("asking") { app.store.statuses[work.id!] == .checking }
        _ = try app.workspaces.create(name: "Other", repos: [])
        await check.value
        guard case .status(let status, _)? = app.store.statuses[work.id!] else { Issue.record("no status"); return }
        #expect(status.email == "a@example.com" && app.store.statuses[other.id!] == nil)
    }

    /// Only the Account's own processes have the old login; one at work goes on until its next message.
    @Test func aNewLoginReachesOnlyItsAccountsProcesses() async throws {
        let app = try App(), idle = SessionID("idle"), busy = SessionID("busy"), other = SessionID("other")
        app.answerLogins()
        let work = try app.onWork()
        for id in [idle, busy] { try app.write(id, in: "work") }
        try app.write(other, in: "codex")
        app.running = [idle, busy, other]
        app.atWork = [busy, other]
        app.store.logIn(to: work)
        try await eventually("the page") { app.pages.count == 1 }
        _ = try app.workspaces.create(name: "Other", repos: [])
        app.endLogin(try #require(app.codex.sessions.last))
        try await eventually("checked") { if case .status? = app.store.statuses[work.id!] { true } else { false } }
        #expect(app.stopped == [idle] && app.store.outdatedProcesses == [busy] && app.store.browserLogin == nil && app.message == nil)
        app.store.outdatedProcessEnded(busy)
        #expect(app.store.outdatedProcesses.isEmpty)
    }

    /// Log In… twice before the first has its page: only the last one's opens, and the other's process ends.
    @Test func theLastOfTwoLoginsAtOnceIsTheOne() async throws {
        let app = try App()
        app.answerLogins()
        let work = try app.onWork()
        app.store.logIn(to: app.store.account(AccountKey(.codex)))
        app.store.logIn(to: work)
        try await eventually("both asked") { app.codex.sessions.filter { !app.codex.sent($0, "account/login/start").isEmpty }.count == 2 }
        try await eventually("one is cancelled") { app.codex.sessions.filter { !app.codex.sent($0, "account/login/cancel").isEmpty }.count == 1 }
        let given = try #require(app.codex.sessions.first { !app.codex.sent($0, "account/login/cancel").isEmpty })
        app.endLogin(given, success: false)
        try await eventually("its process ends") { app.codex.connection(given)?.terminated == true }
        try await eventually("the page") { !app.pages.isEmpty }
        #expect(app.pages.count == 1 && app.store.browserLogin?.account == work && app.message == nil)
    }

    /// The first login's end, told late, isn't the second's: it can still be cancelled.
    @Test func aLoginBegunAgainOutlivesTheFirstsEnd() async throws {
        let app = try App()
        app.answerLogins()
        let work = try app.onWork()
        app.store.logIn(to: work)
        try await eventually("a page") { app.pages.count == 1 }
        app.store.logIn(to: work)
        try await eventually("another") { app.pages.count == 2 }
        let (first, second) = (app.codex.sessions[0], app.codex.sessions[1])
        app.endLogin(first, success: false)
        try await eventually("the first ends") { app.codex.connection(first)?.terminated == true }
        #expect(app.store.browserLogin?.account == work && app.message == nil)
        app.store.cancelBrowserLogin()
        try await eventually("cancelled") { !app.codex.sent(second, "account/login/cancel").isEmpty }
        app.endLogin(second, success: false)
        try await eventually("over") { app.store.browserLogin == nil }
    }

    @Test func aLoginInTheEnvironmentIsSaid() throws {
        let app = try App(environment: ["CODEX_ACCESS_TOKEN": "x"])
        #expect(app.store.environmentWarning(.codex)?.contains("CODEX_ACCESS_TOKEN") == true && app.store.environmentWarning(.claudeCode) == nil)
        let status = AccountStatusCheck.status(AccountAuthStatus(loggedIn: true, method: "api_key", apiKeySource: "ANTHROPIC_API_KEY"), at: Date())
        #expect(app.store.environmentWarning(.claudeCode, status: status)?.contains("ANTHROPIC_API_KEY") == true)
    }

    @Test func aRemovedAccountsWorkspacesUseTheDefaultOne() async throws {
        let app = try App(), work = try app.onWork()
        #expect(app.store.workspaces(using: work.id!).map(\.name) == ["W"])
        app.store.remove(work.id!)
        try await eventually("the default one") { app.store.workspaceAccount(.codex).isDefault }
        #expect(app.store.all(of: .codex).count == 1 && app.message == nil)
        app.store.remove(app.store.workspaceAccount(.codex).id!)
        #expect(app.message?.hasPrefix("Couldn't remove") == true)
    }
}
