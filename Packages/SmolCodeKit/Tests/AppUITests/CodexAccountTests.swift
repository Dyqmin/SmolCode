import AppCore
import Foundation
import Runners
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

/// Codex's Accounts (ADR 0228): a folder each, one per Workspace beside Claude Code's.
@MainActor
struct CodexAccountTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "codex-accounts-\(UUID().uuidString)").resolvingSymlinksInPath()
    private var work: URL { root.appending(path: "codex-work") }

    private func makeModel() throws -> (AppModel, FakeCodex, Int64) {
        for folder in ["codex/sessions", "codex-work/sessions", "repo"] {
            try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        let model = try AppModel(paths: AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex")),
                                 inMemoryIndex: true, defaults: MemoryDefaults())
        let codex = FakeCodex()
        model.harnesses.codex.launcher = codex
        return (model, codex, try model.workspaces.create(name: "W", repos: []).id!)
    }
    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition(), "\(what)")
    }
    /// A Workspace on a second Codex Account, and a new Codex Session in it.
    private func onWork(_ model: AppModel, _ ws: Int64) async throws -> (AccountRecord, SessionID) {
        let account = try model.accounts.add(.codex, name: "Work", folder: work.path)
        try model.workspaces.update(ws, name: "W", repos: [], accounts: [account.id!])
        try await eventually("the Workspace has it") { model.accounts.workspaceAccount(.codex) == account }
        let id = model.startNewSession(folder: root.appending(path: "repo"))
        model.setDraftHarness(.codex, for: id)
        return (account, id)
    }

    @Test func aNewSessionRunsUnderItsHarnesssAccountOfTheWorkspace() async throws {
        let (model, _, ws) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let (account, id) = try await onWork(model, ws)
        #expect(model.accounts.account(of: id) == account && model.harnesses.codex.home(of: id)?.path == work.path)
        #expect(model.driver(of: id).environment(of: account) == ["CODEX_HOME": work.path])
        #expect(model.planUsageTitle(model.planUsageKey) == "Plan usage · Codex · Work")
        #expect(model.accounts.names(of: try #require(model.workspaces.current)) == "Work")
        // Claude Code's in the same Workspace is still the default one.
        model.setDraftHarness(.claudeCode, for: id)
        #expect(model.accounts.account(of: id) == model.accounts.workspaceAccount(.claudeCode) && model.accounts.account(of: id).isDefault)
        #expect(!model.sessionFacts.contains { $0.icon == "person.crop.circle" })
    }

    @Test func aSessionsAccountIsTheFolderItsFileIsIn() throws {
        let (model, _, _) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let account = AccountRecord(id: 9, harness: .codex, name: "Work", configDir: work.path)
        #expect(model.harnesses.codex.setAccounts([.default(.codex), account]))
        let driver = model.harnesses.codex
        #expect(driver.account(owning: work.appending(path: "sessions/x.jsonl")) == account)
        #expect(driver.account(owning: root.appending(path: "codex/sessions/x.jsonl"))?.isDefault == true)
        #expect(driver.owns(work.appending(path: "sessions/x.jsonl")) && !driver.owns(root.appending(path: "elsewhere/x.jsonl")))
        #expect(!model.harnesses.codex.setAccounts([.default(.codex), account]))
    }

    @Test func aFolderThatIsntThereOrIsTakenIsRefused() throws {
        let (model, _, _) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: AccountFormError.self) { try model.accounts.add(.codex, name: "X", folder: root.appending(path: "nowhere").path) }
        #expect(throws: AccountFormError.self) { try model.accounts.add(.codex, name: "X", folder: root.appending(path: "codex").path) }
    }

    /// A new folder's config names no model; the models are each Account's own.
    @Test func aNewFolderShowsCodexsDefaultModel() async throws {
        let (model, _, ws) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let (account, id) = try await onWork(model, ws)
        #expect(model.currentModelName(id) == "Model")
        model.harnesses.codex.store(CodexCatalog(models: [.init(id: "a", name: "A", summary: "", efforts: [], defaultEffort: nil),
                                                          .init(id: "b", name: "B", summary: "", isDefault: true, efforts: [], defaultEffort: nil)]), of: account.key)
        #expect(model.currentModelName(id) == "B" && model.harnesses.codex.turnSettings(id).model == nil)
        #expect(model.harnesses.codex.catalogs[AccountKey(.codex)] == nil)
    }

    @Test func anAPIKeyHasNoPlanLimits() async throws {
        let (model, codex, ws) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        codex.answers.withLock { $0["getAuthStatus"] = #"{"authMethod":"apikey","authToken":null,"requiresOpenaiAuth":true}"# }
        let (_, id) = try await onWork(model, ws)
        model.usage.learn(PlanLimits(windows: [.init(length: 18000, utilization: 0.4, resetsAt: nil)], observedAt: Date()), of: model.planUsageKey)
        await model.send("Hi")
        try await eventually("it's known") { model.accounts.hasNoPlan(model.planUsageKey) }
        #expect(model.usage.limits[model.planUsageKey] == nil && model.accounts.notLoggedIn == nil && !model.accounts.hasNoPlan(AccountKey(.codex)))
        codex.endTurn(id)
        await model.services.pool.shutdownAll()
    }

    @Test func aStartWithoutALoginOffersOne() async throws {
        let (model, codex, ws) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        codex.answers.withLock { $0["getAuthStatus"] = #"{"authMethod":null,"authToken":null,"requiresOpenaiAuth":true}"# }
        let (account, id) = try await onWork(model, ws)
        await model.send("Hi")
        try await eventually("the banner") { model.accounts.notLoggedIn == account }
        codex.endTurn(id)
        await model.services.pool.shutdownAll()
    }

    /// The page opens in the browser; Codex says when it's done. A process at work keeps its login until its next message.
    @Test func loggingInRestartsWhatHadTheOldLogin() async throws {
        let (model, codex, ws) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        codex.answers.withLock {
            $0["account/login/start"] = #"{"type":"chatgpt","loginId":"L","authUrl":"https://auth.example.com/x"}"#
            $0["account/login/cancel"] = #"{"status":"canceled"}"#
            $0["getAuthStatus"] = #"{"authMethod":"chatgpt","authToken":null,"requiresOpenaiAuth":true}"#
            $0["account/read"] = #"{"account":{"type":"chatgpt","email":"a@example.com","planType":"plus","workspaceName":null}}"#
        }
        var pages: [URL] = []
        model.accounts.openPage = { pages.append($0) }
        let (account, id) = try await onWork(model, ws)
        await model.send("Hi")
        try await eventually("its turn runs") { model.runtimes[id]?.isTurnActive == true }

        model.accounts.logIn(to: account)
        try await eventually("the page") { pages.count == 1 && model.accounts.browserLogin?.account == account }
        let helper = try #require(codex.sessions.last)
        #expect(helper != id)
        codex.connection(helper)?.emit(#"{"method":"account/login/completed","params":{"loginId":"L","success":true,"error":null}}"#)
        try await eventually("logged in") { model.accounts.browserLogin == nil && model.accounts.outdatedProcesses == [id] }
        try await eventually("its status") { if case .status(let s, _)? = model.accounts.statuses[account.id!] { s.email == "a@example.com" } else { false } }
        #expect(codex.connection(helper)?.terminated == true && model.runtimes[id]?.isTurnActive == true)

        codex.endTurn(id)
        try await eventually("idle") { model.runtimes[id]?.isTurnActive == false }
        await model.send("Again")
        #expect(codex.sessions.filter { $0 == id }.count == 2 && model.accounts.outdatedProcesses.isEmpty)
        codex.endTurn(id)
        await model.services.pool.shutdownAll()
    }

    @Test func aCancelledLoginSaysNothing() async throws {
        let (model, codex, ws) = try makeModel()
        defer { try? FileManager.default.removeItem(at: root) }
        codex.answers.withLock {
            $0["account/login/start"] = #"{"type":"chatgpt","loginId":"L","authUrl":"https://auth.example.com/x"}"#
            $0["account/login/cancel"] = #"{"status":"canceled"}"#
        }
        model.accounts.openPage = { _ in }
        let (account, _) = try await onWork(model, ws)
        model.accounts.logIn(to: account)
        try await eventually("it runs") { model.accounts.browserLogin != nil }
        model.accounts.cancelBrowserLogin()
        let helper = try #require(codex.sessions.last)
        try await eventually("cancelled") { !codex.sent(helper, "account/login/cancel").isEmpty }
        codex.connection(helper)?.emit(#"{"method":"account/login/completed","params":{"loginId":"L","success":false,"error":"Login was not completed"}}"#)
        try await eventually("over") { model.accounts.browserLogin == nil && codex.connection(helper)?.terminated == true }
        #expect(model.processStatus == nil)
    }
}
