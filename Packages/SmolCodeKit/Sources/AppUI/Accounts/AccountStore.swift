import AppCore
import AppKit
import Foundation
import Observation
import Runners
import SessionIndex

/// Why an Account can't be added, as a sentence for the form.
struct AccountFormError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// An Account's login as its harness told it, or the check running (ADR 0109).
enum AccountStatusCheck: Equatable {
    case checking
    case status(AccountAuthStatus, at: Date)
    case failed(String)
}

/// Accounts (ADRs 0109, 0228): which login and folder of its harness a Session runs and is read under, how each is logged in, and logging in.
/// It never writes to an Account's folder. What the harnesses do differently is their drivers'.
@MainActor @Observable
final class AccountStore {
    /// What it needs of the app.
    struct Needs {
        /// Once the shell's `PATH` is read (ADR 0171). Nil: the app is gone.
        var services: @MainActor () async -> RunnerServices?
        /// The Session a fork that isn't written yet starts from.
        var forkParent: @MainActor (SessionID) -> SessionID?
        /// The Sessions with a headless Runner.
        var sessions: @MainActor () -> [SessionID]
        /// False: it works, and goes on as it was.
        var stopIdleProcess: @MainActor (SessionID) async -> Bool
        /// The app's status line.
        var show: @MainActor (String) -> Void
    }

    struct BrowserLogin {
        /// Which Log In… it's from: the same Account's can begin again before this one's end is told.
        var number: Int
        var account: AccountRecord
        var cancel: @MainActor () async -> Void
    }

    /// The Account each Session not yet in the index runs under (drafts, new Sessions, forks; ADR 0109).
    private var started: [SessionID: Int64] = [:]
    /// Each Account's login as its harness last told it, while the app runs (ADR 0109).
    private(set) var statuses: [Int64: AccountStatusCheck] = [:]
    /// The Account a turn just found logged out, for the Log In banner (ADR 0109).
    private(set) var notLoggedIn: AccountRecord?
    /// Accounts whose Log In… opened Terminal and haven't been seen logged in since: re-checked when the app
    /// becomes active again (the app can't see the login finish).
    private(set) var pendingLogins: Set<Int64> = []
    /// The login that goes on in the browser; one at a time, as the harness's own page needs a port.
    private(set) var browserLogin: BrowserLogin?
    /// The banner about the environment's login was closed.
    private(set) var environmentWarningDismissed = false

    /// Indexed Sessions' Accounts, read once: views ask on every render. Cleared with each sidebar snapshot.
    @ObservationIgnored private var stored: [SessionID: AccountKey] = [:]
    /// Sessions whose process still has an old login, as it was at work: it starts again before the next message.
    @ObservationIgnored private(set) var outdatedProcesses: Set<SessionID> = []
    /// Counts Log In… clicks; the last one is the one that goes on.
    @ObservationIgnored private var lastLogin = 0
    /// Opens a login page, and a login's script in Terminal; tests take them instead.
    @ObservationIgnored var openPage: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    @ObservationIgnored var openScript: @MainActor (URL) -> Void = {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([$0], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    /// Login and provider variables in the app's environment, read once (it can't change while the app runs). They reach every
    /// child and override every Account's stored login (ADR 0109).
    @ObservationIgnored private let environment: [String: String]
    @ObservationIgnored private let store: SessionIndexStore
    @ObservationIgnored private let workspaces: WorkspaceStore
    @ObservationIgnored private let harnesses: HarnessRegistry
    @ObservationIgnored private let usage: UsageStore
    @ObservationIgnored private let needs: Needs

    init(store: SessionIndexStore, workspaces: WorkspaceStore, harnesses: HarnessRegistry, usage: UsageStore,
         environment: [String: String] = ProcessInfo.processInfo.environment, needs: Needs) {
        self.store = store
        self.workspaces = workspaces
        self.harnesses = harnesses
        self.usage = usage
        self.environment = environment
        self.needs = needs
    }

    // MARK: Which there are

    var all: [AccountRecord] { workspaces.sidebar.accounts }

    func all(of harness: Harness) -> [AccountRecord] {
        let own = all.filter { $0.harness == harness }
        return own.isEmpty ? [.default(harness)] : own
    }

    func account(_ key: AccountKey) -> AccountRecord {
        let own = all(of: key.harness)
        return own.first { $0.key == key } ?? own.first(where: \.isDefault) ?? .default(key.harness)
    }

    /// The Account a Workspace (the current one) starts new Sessions of a harness under.
    func workspaceAccount(_ harness: Harness, in workspace: Int64? = nil) -> AccountRecord {
        account(AccountKey(harness, account: (workspace ?? workspaces.currentID).flatMap { workspaces.sidebar.workspaceAccounts[$0]?[harness] }))
    }

    /// "Work, Client": a Workspace's Accounts that aren't the default ones.
    func names(of ws: WorkspaceRecord) -> String {
        var names: [String] = []
        for harness in Harness.allCases {
            let account = workspaceAccount(harness, in: ws.id)
            if !account.isDefault, !names.contains(account.name) { names.append(account.name) }
        }
        return names.joined(separator: ", ")
    }

    /// Workspaces using an Account, for the remove confirmation.
    func workspaces(using accountId: Int64) -> [WorkspaceRecord] {
        workspaces.sidebar.workspaces.filter { $0.id.flatMap { workspaces.sidebar.workspaceAccounts[$0] }?.values.contains(accountId) == true }
    }

    func folderText(of account: AccountRecord) -> String { account.configDir ?? harnesses.driver(account.harness).accountTexts.defaultFolder }

    // MARK: Whose a Session is

    /// The Account a Session runs under: the one whose folder holds its transcript. A Session not written yet
    /// takes the Account it was started under; a fork or side chat, its parent's.
    func account(of id: SessionID) -> AccountRecord {
        if let known = stored[id] { return account(known) }
        let driver = harnesses.driver(of: id), harness = harnesses.harness(of: id)
        if let path = (try? store.session(id))??.path {
            let key = driver.account(owning: URL(fileURLWithPath: path))?.key ?? AccountKey(harness)
            stored[id] = key
            return account(key)
        }
        if let parent = needs.forkParent(id), parent != id { return account(of: parent) }
        return account(AccountKey(harness, account: started[id]))
    }

    /// A new Session, or a draft whose harness changed: it takes the current Workspace's Account.
    func begin(_ id: SessionID, with harness: Harness) { started[id] = workspaceAccount(harness).id }

    /// A nested Session runs under its parent's.
    func inherit(from parent: SessionID, to child: SessionID) { started[child] = account(of: parent).id }

    /// The index was read again: a Session's file may be in another folder.
    func forgetStored() { stored = [:] }

    // MARK: Editing

    /// Adds an Account for a folder path as the user gave it (`~` expanded, nothing else changed). Nothing is
    /// written to the folder.
    /// Throws a sentence for the form.
    @discardableResult
    func add(_ harness: Harness, name: String, folder: String) throws -> AccountRecord {
        if let path = ClaudeConfigFolder.storedPath(folder), let problem = harnesses.driver(harness).problem(withAccountFolder: path) { throw AccountFormError(problem) }
        do {
            return try store.addAccount(harness, name: name, folder: folder)
        } catch SessionIndexStore.AccountError.folderInUse {
            throw AccountFormError("Another Account already uses \(folder).")
        } catch SessionIndexStore.AccountError.notAbsolute {
            throw AccountFormError("The folder must be a full path, like \(harnesses.driver(harness).accountTexts.example) or /Users/you/work.")
        } catch {
            throw AccountFormError("Couldn't add the Account: \(error)")
        }
    }

    func rename(_ id: Int64, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do { try store.renameAccount(id, to: trimmed) } catch { needs.show("Couldn't rename the Account: \(error)") }
    }

    /// Removes our row only: the folder and its login stay. Its Workspaces go back to the Default Account.
    func remove(_ id: Int64) {
        do {
            try store.removeAccount(id)
            statuses[id] = nil
        } catch {
            needs.show("Couldn't remove the Account: \(error)")
        }
    }

    // MARK: How they're logged in

    /// Says when the environment's login wins over a harness's Accounts': from the variables seen at launch, else from
    /// a status check that reported an environment method (ADR 0109).
    func environmentWarning(_ harness: Harness, status: AccountStatusCheck? = nil) -> String? {
        let set = harnesses.driver(harness).overridingCredentials(in: environment)
        if !set.isEmpty {
            return "\(set.joined(separator: ", ")) \(set.count == 1 ? "is" : "are") set in \(AppIdentity.name)'s environment: it overrides every \(harness.name) Account's own login."
        }
        if case .status(let s, _)? = status, s.isFromEnvironment {
            return "The CLI reports a login from the environment (\(s.apiKeySource ?? s.method)): it overrides every Account's own login."
        }
        return nil
    }

    func dismissEnvironmentWarning() { environmentWarningDismissed = true }

    /// A turn failed because of the login: the banner names the Account and offers Log In.
    func loginRequired(by id: SessionID) {
        let account = account(of: id)
        notLoggedIn = account
        note(AccountAuthStatus(loggedIn: false, method: "none"), of: account)
    }

    /// The banner's Later.
    func dismissNotLoggedIn() { notLoggedIn = nil }

    /// What a Session's process said at its start.
    func learn(_ status: AccountAuthStatus, from id: SessionID) {
        if status.loggedIn { note(status, of: account(of: id)) } else { loginRequired(by: id) }
    }

    private func note(_ status: AccountAuthStatus, of account: AccountRecord) {
        if let id = account.id { statuses[id] = .status(status, at: Date()) }
        if status.isAPIKey { usage.forget(account.key) }
        if status.loggedIn, notLoggedIn?.key == account.key { notLoggedIn = nil }
    }

    /// The Account is logged in with an API key.
    func hasNoPlan(_ key: AccountKey) -> Bool {
        guard let id = account(key).id, case .status(let status, _)? = statuses[id] else { return false }
        return status.isAPIKey
    }

    /// Asks the harness for one Account's login. Only on the user's request or after Log In (principle 1).
    func checkStatus(of account: AccountRecord) async {
        guard let id = account.id else { return }
        statuses[id] = .checking
        guard let services = await needs.services()?.ready(for: harnesses.driver(account.harness)) else { return }
        do {
            note(try await harnesses.driver(account.harness).loginStatus(of: account, services: services), of: account)
        } catch {
            statuses[id] = .failed((error as? HarnessRefusal)?.reason ?? String(describing: error))
        }
    }

    // MARK: Logging in

    /// The harness's own login, in front of the user: in Terminal, or on its page in the browser. Waits for the shell's
    /// PATH first, so a CLI installed by nvm or fnm is found (ADR 0171).
    func logIn(to account: AccountRecord) {
        lastLogin += 1
        let number = lastLogin
        Task {
            await browserLogin?.cancel()
            guard let services = await needs.services()?.ready(for: harnesses.driver(account.harness)) else { return }
            do {
                switch try await harnesses.driver(account.harness).logIn(to: account, services: services) {
                case .terminal(let script):
                    notLoggedIn = nil
                    openScript(script)
                    if let id = account.id {
                        statuses[id] = nil
                        pendingLogins.insert(id)
                    }
                case .browser(let page, let ended, let cancel):
                    guard number == lastLogin else {  // another began while this one got its page
                        await cancel()
                        _ = await ended()
                        return
                    }
                    await finishBrowserLogin(number, account, page: page, ended: ended, cancel: cancel)
                }
            } catch {
                needs.show("Couldn't log in: \((error as? HarnessRefusal)?.reason ?? "\(error)")")
            }
        }
    }

    private func finishBrowserLogin(_ number: Int, _ account: AccountRecord, page: URL, ended: @MainActor () async -> String?,
                                    cancel: @escaping @MainActor () async -> Void) async {
        var cancelled = false
        let login = BrowserLogin(number: number, account: account, cancel: { cancelled = true; await cancel() })
        browserLogin = login
        openPage(page)
        let problem = await ended()
        if browserLogin?.number == number { browserLogin = nil }
        if let problem {
            if !cancelled { needs.show("Couldn't log in: \(problem)") }
            return
        }
        // Another login may have other limits; and a running process keeps the one it started with (codex-facts, "Accounts").
        usage.forget(account.key)
        for id in needs.sessions() where self.account(of: id).key == account.key {
            if await !needs.stopIdleProcess(id) { outdatedProcesses.insert(id) }
        }
        await checkStatus(of: account)
    }

    func cancelBrowserLogin() {
        guard let login = browserLogin else { return }
        Task { await login.cancel() }
    }

    /// Back from Terminal: check the Accounts a Log In… was started for, until one reads logged in.
    func recheckPendingLogins() {
        for id in pendingLogins {
            guard let account = all.first(where: { $0.id == id }) else { pendingLogins.remove(id); continue }
            if statuses[id] == .checking { continue }
            Task {
                await checkStatus(of: account)
                if case .status(let s, _)? = statuses[id], s.loggedIn { pendingLogins.remove(id) }
            }
        }
    }

    /// The Session's process with the old login is gone.
    func outdatedProcessEnded(_ id: SessionID) { outdatedProcesses.remove(id) }
}
