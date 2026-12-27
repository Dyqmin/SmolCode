import AppCore
import AppKit
import Runners
import SessionIndex
import SwiftUI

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
                    ForEach(model.accounts.all(of: harness), id: \.key) { a in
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
                if let accountId { model.accounts.remove(accountId) }
                accountId = nil
            }
        } message: {
            let n = accountId.map { model.accounts.workspaces(using: $0).count } ?? 0
            Text("\(n == 1 ? "1 Workspace goes" : "\(n) Workspaces go") back to \(AccountRecord.defaultName). The folder and its login stay; log out in Terminal with \(texts.logOut) first if you want the login gone.")
        }
    }

    private var selected: AccountRecord { model.accounts.account(AccountKey(harness, account: accountId)) }
    private var texts: HarnessAccountTexts { model.harnesses.driver(harness).accountTexts }
    private var check: AccountStatusCheck? { selected.id.flatMap { model.accounts.statuses[$0] } }

    @ViewBuilder private var status: some View {
        let account = selected
        HStack(spacing: theme.spacing.s) {
            Text(model.accounts.folderText(of: account)).font(.ui(.caption)).foregroundStyle(.textSecondary)
                .lineLimit(1).truncationMode(.middle)
            Text("·").foregroundStyle(.textSecondary)
            Text(statusText(account)).font(.ui(.caption)).foregroundStyle(.textSecondary).lineLimit(1)
            Spacer()
            Button("Check") { Task { await model.accounts.checkStatus(of: account) } }
                .buttonStyle(.borderless).font(.ui(.caption))
                .disabled(check == .checking)
            Button("Log In…") { model.accounts.logIn(to: account) }.buttonStyle(.borderless).font(.ui(.caption))
            if !account.isDefault {
                Button("Remove…") { confirmRemove = true }.buttonStyle(.borderless).font(.ui(.caption))
            }
        }
        if model.accounts.browserLogin?.account == account {
            HStack(spacing: theme.spacing.s) {
                Text("Finish logging in in your browser.").font(.ui(.caption)).foregroundStyle(.textSecondary)
                Button("Cancel") { model.accounts.cancelBrowserLogin() }.buttonStyle(.borderless).font(.ui(.caption))
            }
        }
        if let id = account.id, model.accounts.pendingLogins.contains(id) {
            HStack(spacing: theme.spacing.s) {
                Text("Finish logging in in Terminal.").font(.ui(.caption)).foregroundStyle(.textSecondary)
                Button("Done? Check Again") { Task { await model.accounts.checkStatus(of: account) } }
                    .buttonStyle(.borderless).font(.ui(.caption))
            }
        }
        if let warning = model.accounts.environmentWarning(harness, status: check) {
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
                        let added = try model.accounts.add(harness, name: newName.trimmingCharacters(in: .whitespaces), folder: newPath)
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
