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

/// Accounts (ADR 0109): which CLI config folder a Session runs and is read under.
extension AppModel {
    var accounts: [AccountRecord] { sidebar.accounts }

    var defaultAccount: AccountRecord {
        accounts.first(where: \.isDefault) ?? AccountRecord(id: AccountRecord.defaultID, name: AccountRecord.defaultName, configDir: nil)
    }

    func account(id: Int64?) -> AccountRecord {
        id.flatMap { id in accounts.first { $0.id == id } } ?? defaultAccount
    }

    /// The Account the current Workspace starts new Sessions under.
    var workspaceAccount: AccountRecord {
        let ws = currentWorkspaceID.flatMap { id in sidebar.workspaces.first { $0.id == id } }
        return account(id: ws?.accountId)
    }

    /// The Account a Session runs under: the one whose folder holds its transcript. A Session not written yet
    /// takes the Account it was started under; a fork or side chat, its parent's.
    func account(of id: SessionID) -> AccountRecord {
        if let path = (try? store.session(id))??.path { return account(ofTranscript: path) }
        if let parent = pendingForks[id]?.from, parent != id { return account(of: parent) }
        return account(id: sessionAccounts[id])
    }

    /// The Account whose `projects` folder holds this transcript path (the index stores resolved paths).
    func account(ofTranscript path: String) -> AccountRecord {
        let byRoot = zip(accounts, Self.projectsRoots(accounts, paths: paths))
        let match = byRoot.first { path.hasPrefix($0.1.resolvingSymlinksInPath().path + "/") }
        return match?.0 ?? defaultAccount
    }

    /// The JSONL path the CLI will use under the Session's Account:
    /// `<projects>/<cwd with non-alphanumerics as "-">/<id>.jsonl` (cli-facts).
    func transcriptURL(cwd: URL, id: SessionID) -> URL {
        Self.transcriptURL(projects: projectsRoot(of: account(of: id)), cwd: cwd, id: id)
    }

    func projectsRoot(of account: AccountRecord) -> URL {
        account.isDefault ? paths.claudeProjects : account.config.projects
    }

    /// The CLI's config file for MCP servers: `~/.claude.json` for the Default Account (or beside the launch
    /// override's projects folder), `<folder>/.claude.json` otherwise.
    func claudeJSON(of id: SessionID) -> URL {
        let account = account(of: id)
        return account.isDefault ? paths.claudeJSON : account.config.claudeJSON
    }

    /// Every Account's `projects` folder, the Default Account's from `paths` (fixtures can override it).
    static func projectsRoots(_ accounts: [AccountRecord], paths: AppPaths) -> [URL] {
        let all = accounts.isEmpty ? [AccountRecord(id: AccountRecord.defaultID, name: AccountRecord.defaultName, configDir: nil)] : accounts
        return all.map { $0.isDefault ? paths.claudeProjects : $0.config.projects }
    }

    func liveSessionFolders(_ accounts: [AccountRecord]) -> [URL] {
        let all = accounts.isEmpty ? [defaultAccount] : accounts
        return all.map(\.config.liveSessions)
    }

    /// The Accounts changed: read and watch their folders. Spawns nothing.
    func accountsChanged(_ accounts: [AccountRecord]) {
        let roots = Self.projectsRoots(accounts, paths: paths)
        activity.setRegistryFolders(liveSessionFolders(accounts))
        _servicesIfCreated?.locks.registry.directories = liveSessionFolders(accounts)
        guard roots != indexedRoots else { return }
        indexedRoots = roots
        let indexer = indexer
        if watcher != nil { startProjectsWatcher() }
        Task {
            await indexer.setProjectsRoots(roots)
            await indexInBackground()
        }
    }

    /// FSEvents on every Account's `projects` folder.
    func startProjectsWatcher() {
        watcher?.stop()
        let indexer = indexer
        watcher = ProjectsWatcher(roots: indexedRoots) { [weak self] urls in
            Task { @MainActor in self?.activity.transcriptsChanged(urls) }
            Task { _ = try? await indexer.filesChanged(urls, open: await self?.selectedSessionID) }
        }
        watcher?.start()
    }

    /// The same for Codex's Sessions (ADR 0213).
    func startCodexWatcher() {
        guard let home = paths.codexHome else { return }
        let indexer = indexer
        codexWatcher = CodexWatcher(home: home) { [weak self] urls in
            Task { @MainActor in self?.activity.transcriptsChanged(urls) }
            Task { _ = try? await indexer.filesChanged(urls, open: await self?.selectedSessionID) }
        }
        codexWatcher?.start()
    }

    // MARK: Editing

    /// Adds an Account for a folder path as the user gave it (`~` expanded, nothing else changed). Nothing is
    /// written to the folder.
    /// Throws a sentence for the form.
    @discardableResult
    func addAccount(name: String, folder: String) throws -> AccountRecord {
        do {
            return try store.addAccount(name: name, folder: folder)
        } catch SessionIndexStore.AccountError.folderInUse {
            throw AccountFormError("Another Account already uses \(folder).")
        } catch SessionIndexStore.AccountError.notAbsolute {
            throw AccountFormError("The folder must be a full path, like ~/.claude-work or /Users/you/.claude-work.")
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

    func setAccount(_ accountId: Int64, ofWorkspace workspaceId: Int64) {
        do { try store.setWorkspaceAccount(workspaceId, to: accountId) } catch { processStatus = "Couldn't change the Account: \(error)" }
    }

    /// Workspaces using an Account, for the remove confirmation.
    func workspaces(using accountId: Int64) -> [WorkspaceRecord] {
        sidebar.workspaces.filter { $0.accountId == accountId }
    }

    // MARK: Login

    /// Says when the environment's login wins over the Accounts': from the variables seen at launch, else from
    /// a status check that reported an environment method (ADR 0109).
    func environmentLoginWarning(status: AccountStatusCheck? = nil) -> String? {
        if !environmentCredentials.isEmpty {
            let names = environmentCredentials.joined(separator: ", ")
            return "\(names) \(environmentCredentials.count == 1 ? "is" : "are") set in \(AppIdentity.name)'s environment: it overrides every Account's own login."
        }
        if case .status(let s, _)? = status, s.isFromEnvironment {
            return "The CLI reports a login from the environment (\(s.apiKeySource ?? s.method)): it overrides every Account's own login."
        }
        return nil
    }

    /// A headless turn failed with `authentication_failed`: the banner names the Account and offers Log In.
    func notLoggedIn(_ id: SessionID) {
        let account = account(of: id)
        notLoggedInAccount = account
        if let accountId = account.id {
            accountStatus[accountId] = .status(AccountAuthStatus(loggedIn: false, method: "none"), at: Date())
        }
    }

    /// `claude auth status` for one Account. Only on the user's request or after Log In (principle 1).
    func checkAccountStatus(_ account: AccountRecord) async {
        guard let id = account.id else { return }
        accountStatus[id] = .checking
        let services = await readyServices()
        guard let executable = services.executable else {
            accountStatus[id] = .failed("The claude command wasn't found.")
            return
        }
        do {
            let status = try await AccountAuth.status(supervisor: services.supervisor, executable: executable, config: account.config,
                                                      cwd: paths.support.appending(path: "UsageCheck"),
                                                      environment: services.environment.values)
            accountStatus[id] = .status(status, at: Date())
        } catch {
            accountStatus[id] = .failed(String(describing: error))
        }
    }

    /// Opens Terminal with `claude auth login` under the Account's folder: the CLI's own login, visible to the
    /// user. The script lives in the app's support folder, never in the config folder. Waits for the shell's
    /// PATH first, so a `claude` installed by nvm or fnm is found (ADR 0171).
    func logIn(_ account: AccountRecord) {
        Task { await logIn(account, executable: await readyServices().executable) }
    }

    private func logIn(_ account: AccountRecord, executable: URL?) async {
        guard let executable else {
            processStatus = "Couldn't log in: \(LaunchError.claudeNotFound)"
            return
        }
        let folder = paths.support.appending(path: "Login")
        let script = folder.appending(path: "log-in-\(account.id ?? 0).command")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try AccountAuth.loginScript(executable: executable, config: account.config).write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch {
            processStatus = "Couldn't prepare the login: \(error)"
            return
        }
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration(),
                                completionHandler: nil)
        if let id = account.id {
            accountStatus[id] = nil
            pendingLogins.insert(id)
        }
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
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Binding var accountId: Int64
    @State private var adding = false
    @State private var newName = ""
    /// Exactly what the terminal passes as `CLAUDE_CONFIG_DIR`: the CLI keeps the login per path string.
    @State private var newPath = ""
    @State private var confirmRemove = false
    @State private var formError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            HStack {
                Picker("Account", selection: $accountId) {
                    ForEach(model.accounts) { a in
                        Text(a.name).tag(a.id ?? AccountRecord.defaultID)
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
                model.removeAccount(accountId)
                accountId = AccountRecord.defaultID
            }
        } message: {
            let n = model.workspaces(using: accountId).count
            Text("\(n == 1 ? "1 Workspace goes" : "\(n) Workspaces go") back to \(AccountRecord.defaultName). The folder and its login stay; log out in Terminal with claude auth logout first if you want the login gone.")
        }
    }

    private var selected: AccountRecord { model.account(id: accountId) }

    @ViewBuilder private var status: some View {
        let account = selected
        HStack(spacing: theme.spacing.s) {
            Text(account.configDir ?? "~/.claude").font(.ui(.caption)).foregroundStyle(.textSecondary)
                .lineLimit(1).truncationMode(.middle)
            Text("·").foregroundStyle(.textSecondary)
            Text(statusText(account)).font(.ui(.caption)).foregroundStyle(.textSecondary).lineLimit(1)
            Spacer()
            Button("Check") { Task { await model.checkAccountStatus(account) } }
                .buttonStyle(.borderless).font(.ui(.caption))
                .disabled(model.accountStatus[accountId] == .checking)
            Button("Log In…") { model.logIn(account) }.buttonStyle(.borderless).font(.ui(.caption))
            if !account.isDefault {
                Button("Remove…") { confirmRemove = true }.buttonStyle(.borderless).font(.ui(.caption))
            }
        }
        if model.pendingLogins.contains(accountId) {
            HStack(spacing: theme.spacing.s) {
                Text("Finish logging in in Terminal.").font(.ui(.caption)).foregroundStyle(.textSecondary)
                Button("Done? Check Again") { Task { await model.checkAccountStatus(account) } }
                    .buttonStyle(.borderless).font(.ui(.caption))
            }
        }
        if let warning = model.environmentLoginWarning(status: model.accountStatus[accountId]) {
            Label(warning, systemImage: "exclamationmark.triangle")
                .font(.ui(.caption)).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func statusText(_ account: AccountRecord) -> String {
        switch model.accountStatus[account.id ?? AccountRecord.defaultID] {
        case nil: "Login not checked"
        case .checking?: "Checking…"
        case .failed(let message)?: "Couldn't check: \(message)"
        case .status(let s, _)?:
            if !s.loggedIn { "Not logged in" }
            else { ["Logged in", s.email, s.organization].compactMap { $0 }.joined(separator: " · ") }
        }
    }

    private var newAccountForm: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            TextField("Account name", text: $newName, prompt: Text("Work"))
            HStack {
                TextField("Folder", text: $newPath, prompt: Text("~/.claude-work"))
                    .font(.ui(.body).monospaced())
                Button("Choose…", action: chooseFolder)
            }
            Text("The CLI's folder for this login, settings and Sessions. If you already use it in the terminal, type it exactly as CLAUDE_CONFIG_DIR is set there (no symlink resolved, no slash added or removed): the CLI keeps the login per path, so another spelling shows as logged out. A new folder is filled by the CLI at the first run.")
                .font(.ui(.caption)).foregroundStyle(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let formError { Text(formError).font(.ui(.caption)).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { resetForm() }
                Button("Add Account") {
                    do {
                        let added = try model.addAccount(name: newName.trimmingCharacters(in: .whitespaces), folder: newPath)
                        accountId = added.id ?? AccountRecord.defaultID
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
