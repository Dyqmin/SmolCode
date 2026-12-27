import AppCore
import AppKit
import Foundation
import Runners
import SessionIndex
import SwiftUI

/// A `claude auth status` reading, or the check running (ADR 0109).
struct AccountFormError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

enum AccountStatusCheck: Equatable {
    case checking
    case status(AccountAuthStatus, at: Date)
    case failed(String)
}

/// Accounts (ADRs 0109, 0228): which login and folder of its harness a Session runs and is read under.
extension AppModel {
    var accounts: [AccountRecord] { workspaces.sidebar.accounts }

    func accounts(of harness: Harness) -> [AccountRecord] {
        let own = accounts.filter { $0.harness == harness }
        return own.isEmpty ? [.default(harness)] : own
    }

    func account(_ key: AccountKey) -> AccountRecord {
        let own = accounts(of: key.harness)
        return own.first { $0.key == key } ?? own.first(where: \.isDefault) ?? .default(key.harness)
    }

    /// The Account a Workspace (the current one) starts new Sessions of a harness under.
    func workspaceAccount(_ harness: Harness, in workspace: Int64? = nil) -> AccountRecord {
        account(AccountKey(harness, account: (workspace ?? workspaces.currentID).flatMap { workspaces.sidebar.workspaceAccounts[$0]?[harness] }))
    }

    /// "Work, Client": a Workspace's Accounts that aren't the default ones.
    func accountNames(of ws: WorkspaceRecord) -> String {
        var names: [String] = []
        for harness in Harness.allCases {
            let account = workspaceAccount(harness, in: ws.id)
            if !account.isDefault, !names.contains(account.name) { names.append(account.name) }
        }
        return names.joined(separator: ", ")
    }

    func folderText(of account: AccountRecord) -> String { account.configDir ?? harnesses.driver(account.harness).accountTexts.defaultFolder }

    /// The Account a Session runs under: the one whose folder holds its transcript. A Session not written yet
    /// takes the Account it was started under; a fork or side chat, its parent's.
    func account(of id: SessionID) -> AccountRecord {
        if let known = storedAccounts[id] { return account(known) }
        let driver = driver(of: id), harness = harness(of: id)
        if let path = (try? store.session(id))??.path {
            let key = driver.account(owning: URL(fileURLWithPath: path))?.key ?? AccountKey(harness)
            storedAccounts[id] = key
            return account(key)
        }
        if let parent = pendingForks[id]?.from, parent != id { return account(of: parent) }
        return account(AccountKey(harness, account: sessionAccounts[id]))
    }

    /// The JSONL path the CLI will use under the Session's Account:
    /// `<projects>/<cwd with non-alphanumerics as "-">/<id>.jsonl` (cli-facts).
    func transcriptURL(cwd: URL, id: SessionID) -> URL {
        Self.transcriptURL(projects: harnesses.claude.projects(of: account(of: id)), cwd: cwd, id: id)
    }

    /// The CLI's config file for MCP servers: `~/.claude.json` for the Default Account (or beside the launch
    /// override's projects folder), `<folder>/.claude.json` otherwise.
    func claudeJSON(of id: SessionID) -> URL {
        let account = account(of: id)
        return account.isDefault ? paths.claudeJSON : account.config.claudeJSON
    }

    /// The Accounts changed: read and watch their folders. Spawns nothing.
    func accountsChanged(_ accounts: [AccountRecord]) {
        guard harnesses.setAccounts(accounts) else { return }
        activity.setRegistryFolders(harnesses.liveSessionFolders)
        _servicesIfCreated?.locks.registry.directories = harnesses.liveSessionFolders
        let indexer = indexer, folders = harnesses.indexedFolders
        Task {
            await indexer.setFolders(projects: folders.projects, codexHomes: folders.codexHomes)
            await indexInBackground()
        }
    }

    /// Follows every harness's transcripts as they change.
    func watchTranscripts() {
        let indexer = indexer
        harnesses.startWatching { [weak self] urls in
            Task { @MainActor in self?.activity.transcriptsChanged(urls) }
            Task { _ = try? await indexer.filesChanged(urls, open: await self?.selectedSessionID) }
        } working: { [weak self] in self?.activity.setReported($1, of: $0) }
    }

    // MARK: Editing

    /// Adds an Account for a folder path as the user gave it (`~` expanded, nothing else changed). Nothing is
    /// written to the folder.
    /// Throws a sentence for the form.
    @discardableResult
    func addAccount(_ harness: Harness, name: String, folder: String) throws -> AccountRecord {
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

    func renameAccount(_ id: Int64, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do { try store.renameAccount(id, to: trimmed) } catch { processStatus = "Couldn't rename the Account: \(error)" }
    }

    /// Removes our row only: the folder and its login stay. Its Workspaces go back to the Default Account.
    func removeAccount(_ id: Int64) {
        do {
            try store.removeAccount(id)
            accountStatus[id] = nil
        } catch {
            processStatus = "Couldn't remove the Account: \(error)"
        }
    }

    /// Workspaces using an Account, for the remove confirmation.
    func workspaces(using accountId: Int64) -> [WorkspaceRecord] {
        workspaces.sidebar.workspaces.filter { $0.id.flatMap { workspaces.sidebar.workspaceAccounts[$0] }?.values.contains(accountId) == true }
    }

    // MARK: Login

    /// Says when the environment's login wins over a harness's Accounts': from the variables seen at launch, else from
    /// a status check that reported an environment method (ADR 0109).
    func environmentLoginWarning(_ harness: Harness, status: AccountStatusCheck? = nil) -> String? {
        let set = harnesses.driver(harness).overridingCredentials(in: launchEnvironment)
        if !set.isEmpty {
            return "\(set.joined(separator: ", ")) \(set.count == 1 ? "is" : "are") set in \(AppIdentity.name)'s environment: it overrides every \(harness.name) Account's own login."
        }
        if case .status(let s, _)? = status, s.isFromEnvironment {
            return "The CLI reports a login from the environment (\(s.apiKeySource ?? s.method)): it overrides every Account's own login."
        }
        return nil
    }

    /// A turn failed because of the login: the banner names the Account and offers Log In.
    func notLoggedIn(_ id: SessionID) {
        let account = account(of: id)
        notLoggedInAccount = account
        noteLogin(AccountAuthStatus(loggedIn: false, method: "none"), of: account)
    }

    /// What a Session's process said at its start.
    func loginLearned(_ status: AccountAuthStatus, for id: SessionID) {
        if status.loggedIn { noteLogin(status, of: account(of: id)) } else { notLoggedIn(id) }
    }

    private func noteLogin(_ status: AccountAuthStatus, of account: AccountRecord) {
        if let id = account.id { accountStatus[id] = .status(status, at: Date()) }
        if status.isAPIKey { usage.forget(account.key) }
        if status.loggedIn, notLoggedInAccount?.key == account.key { notLoggedInAccount = nil }
    }

    /// The Account is logged in with an API key.
    func hasNoPlan(_ key: AccountKey) -> Bool {
        guard let id = account(key).id, case .status(let status, _)? = accountStatus[id] else { return false }
        return status.isAPIKey
    }

    /// Asks the harness for one Account's login. Only on the user's request or after Log In (principle 1).
    func checkAccountStatus(_ account: AccountRecord) async {
        guard let id = account.id else { return }
        accountStatus[id] = .checking
        do {
            noteLogin(try await harnesses.driver(account.harness).loginStatus(of: account, services: await readyServices()), of: account)
        } catch {
            accountStatus[id] = .failed((error as? HarnessRefusal)?.reason ?? String(describing: error))
        }
    }

    /// The harness's own login, in front of the user: in Terminal, or on its page in the browser. Waits for the shell's
    /// PATH first, so a CLI installed by nvm or fnm is found (ADR 0171).
    func logIn(_ account: AccountRecord) {
        Task {
            await browserLogin?.cancel()
            do {
                switch try await harnesses.driver(account.harness).logIn(to: account, services: await readyServices()) {
                case .terminal(let script):
                    notLoggedInAccount = nil
                    let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
                    NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration(),
                                            completionHandler: nil)
                    if let id = account.id {
                        accountStatus[id] = nil
                        pendingLogins.insert(id)
                    }
                case .browser(let page, let ended, let cancel):
                    await finishBrowserLogin(account, page: page, ended: ended, cancel: cancel)
                }
            } catch {
                processStatus = "Couldn't log in: \((error as? HarnessRefusal)?.reason ?? "\(error)")"
            }
        }
    }

    private func finishBrowserLogin(_ account: AccountRecord, page: URL, ended: @MainActor () async -> String?, cancel: @escaping @MainActor () async -> Void) async {
        var cancelled = false
        let login = BrowserLogin(account: account, cancel: { cancelled = true; await cancel() })
        browserLogin = login
        openLoginPage(page)
        let problem = await ended()
        if browserLogin?.account == account { browserLogin = nil }
        if let problem {
            if !cancelled { processStatus = "Couldn't log in: \(problem)" }
            return
        }
        // Another login may have other limits; and a running process keeps the one it started with (codex-facts, "Accounts").
        usage.forget(account.key)
        for id in runtimes.keys where driver(of: id).accountKey(of: id) == account.key {
            if await !stopIdleProcess(of: id) { outdatedProcesses.insert(id) }
        }
        await checkAccountStatus(account)
    }

    func cancelBrowserLogin() {
        guard let login = browserLogin else { return }
        Task { await login.cancel() }
    }

    /// Back from Terminal: check the Accounts a Log In… was started for, until one reads logged in.
    func recheckPendingLogins() {
        for id in pendingLogins {
            guard let account = accounts.first(where: { $0.id == id }) else { pendingLogins.remove(id); continue }
            if accountStatus[id] == .checking { continue }
            Task {
                await checkAccountStatus(account)
                if case .status(let s, _)? = accountStatus[id], s.loggedIn { pendingLogins.remove(id) }
            }
        }
    }
}

// MARK: - Views

/// The Workspace editor's Account row (ADR 0109): which Account the Workspace's new Sessions run under, its
/// login as the CLI last reported it, and adding, checking, logging in to and removing Accounts.
struct AccountPicker: View {
    let harness: Harness
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    /// Nil: the Default Account.
    @Binding var accountId: Int64?
    @State private var adding = false
    @State private var newName = ""
    /// Exactly what the terminal passes as `CLAUDE_CONFIG_DIR`: the CLI keeps the login per path string.
    @State private var newPath = ""
    @State private var confirmRemove = false
    @State private var formError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            HStack {
                Picker(model.harnesses.withAccounts([:]).count > 1 ? "\(harness.name) Account" : "Account", selection: $accountId) {
                    ForEach(model.accounts(of: harness), id: \.key) { a in
                        Text(a.name).tag(a.key.account)
                    }
                }
                .fixedSize()
                Button("New Account…") { adding = true }.buttonStyle(.borderless)
                Spacer()
            }
            status
            if adding { newAccountForm }
        }
        .confirmationDialog("Remove “\(selected.name)”?", isPresented: $confirmRemove) {
            Button("Remove Account", role: .destructive) {
                if let accountId { model.removeAccount(accountId) }
                accountId = nil
            }
        } message: {
            let n = accountId.map { model.workspaces(using: $0).count } ?? 0
            Text("\(n == 1 ? "1 Workspace goes" : "\(n) Workspaces go") back to \(AccountRecord.defaultName). The folder and its login stay; log out in Terminal with \(texts.logOut) first if you want the login gone.")
        }
    }

    private var selected: AccountRecord { model.account(AccountKey(harness, account: accountId)) }
    private var texts: HarnessAccountTexts { model.harnesses.driver(harness).accountTexts }
    private var check: AccountStatusCheck? { selected.id.flatMap { model.accountStatus[$0] } }

    @ViewBuilder private var status: some View {
        let account = selected
        HStack(spacing: theme.spacing.s) {
            Text(model.folderText(of: account)).font(.ui(.caption)).foregroundStyle(.textSecondary)
                .lineLimit(1).truncationMode(.middle)
            Text("·").foregroundStyle(.textSecondary)
            Text(statusText(account)).font(.ui(.caption)).foregroundStyle(.textSecondary).lineLimit(1)
            Spacer()
            Button("Check") { Task { await model.checkAccountStatus(account) } }
                .buttonStyle(.borderless).font(.ui(.caption))
                .disabled(check == .checking)
            Button("Log In…") { model.logIn(account) }.buttonStyle(.borderless).font(.ui(.caption))
            if !account.isDefault {
                Button("Remove…") { confirmRemove = true }.buttonStyle(.borderless).font(.ui(.caption))
            }
        }
        if model.browserLogin?.account == account {
            HStack(spacing: theme.spacing.s) {
                Text("Finish logging in in your browser.").font(.ui(.caption)).foregroundStyle(.textSecondary)
                Button("Cancel") { model.cancelBrowserLogin() }.buttonStyle(.borderless).font(.ui(.caption))
            }
        }
        if let id = account.id, model.pendingLogins.contains(id) {
            HStack(spacing: theme.spacing.s) {
                Text("Finish logging in in Terminal.").font(.ui(.caption)).foregroundStyle(.textSecondary)
                Button("Done? Check Again") { Task { await model.checkAccountStatus(account) } }
                    .buttonStyle(.borderless).font(.ui(.caption))
            }
        }
        if let warning = model.environmentLoginWarning(harness, status: check) {
            Label(warning, systemImage: "exclamationmark.triangle")
                .font(.ui(.caption)).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func statusText(_ account: AccountRecord) -> String {
        switch check {
        case nil: "Login not checked"
        case .checking?: "Checking…"
        case .failed(let message)?: "Couldn't check: \(message)"
        case .status(let s, _)?:
            if !s.loggedIn { "Not logged in" }
            else if s.isAPIKey { "Logged in with an API key" }
            else { ["Logged in", s.email, s.organization].compactMap { $0 }.joined(separator: " · ") }
        }
    }

    private var newAccountForm: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            TextField("Account name", text: $newName, prompt: Text("Work"))
            HStack {
                TextField("Folder", text: $newPath, prompt: Text(texts.example))
                    .font(.ui(.body).monospaced())
                Button("Choose…", action: chooseFolder)
            }
            Text(texts.folderHelp)
                .font(.ui(.caption)).foregroundStyle(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let formError { Text(formError).font(.ui(.caption)).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { resetForm() }
                Button("Add Account") {
                    do {
                        let added = try model.addAccount(harness, name: newName.trimmingCharacters(in: .whitespaces), folder: newPath)
                        accountId = added.id
                        resetForm()
                    } catch {
                        formError = String(describing: error)
                    }
                }
                .disabled(ClaudeConfigFolder.storedPath(newPath) == nil || newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(theme.spacing.s)
        .background(RoundedRectangle(cornerRadius: theme.radius.small).fill(Color.primary.opacity(0.04)))
    }

    private func resetForm() {
        adding = false
        newName = ""
        newPath = ""
        formError = nil
    }

    /// The system panel, which can make the folder: the app itself never writes into a config folder.
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.prompt = "Use Folder"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                newPath = url.path
                if newName.isEmpty { newName = url.lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            }
        }
    }
}
