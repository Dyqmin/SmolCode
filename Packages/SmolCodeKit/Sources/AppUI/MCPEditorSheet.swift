import AppCore
import Runners
import SwiftUI

/// Opens the MCP servers editor for a Session.
struct MCPEditorRequest: Identifiable, Equatable { let id: SessionID }

/// The Connectors sheet (`/mcp`, the Connectors popover's Manage…; ADRs 0130–0133), laid out like the desktop
/// app's connectors page: Active and Not active, a ⋯ menu per server (Refresh Tools List, Disconnect, Remove…),
/// and a page per server with its tools and when the agent may use each. Adding, removing and signing out are done
/// by the harness, so it writes its own config and the app never does (principle 2).
struct MCPEditorSheet: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: SessionID
    @State private var adding = false
    @State private var draft = MCPServerDraft()
    @State private var problem: String?
    @State private var busy: String?
    @State private var confirming: MCPRow?
    /// The server whose page is open.
    @State private var detail: String?

    var body: some View {
        let rows = model.connectorRows(for: id)
        VStack(alignment: .leading, spacing: 0) {
            if let name = detail, let row = rows.first(where: { $0.name == name }) {
                detailHeader(row)
                Hairline()
                MCPServerDetail(id: id, row: row)
            } else {
                Text("Connectors").font(.ui(.title3).weight(.semibold)).padding([.horizontal, .top], theme.spacing.l)
                Text(intro).font(.ui(.callout)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, theme.spacing.l).padding(.top, theme.spacing.xs).padding(.bottom, theme.spacing.m)
                Hairline()
                if adding { form } else { list(rows) }
            }
            if let problem {
                Label(problem, systemImage: "info.circle").font(.ui(.callout)).foregroundStyle(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, theme.spacing.l).padding(.top, theme.spacing.m)
            }
            HStack {
                if adding {
                    Button("Cancel") { adding = false; problem = nil }
                    Spacer()
                    if busy == "add" { ProgressView().controlSize(.small) }
                    Button("Add Server") { add() }.keyboardShortcut(.defaultAction).disabled(busy != nil)
                } else {
                    if detail == nil {
                        if let scope = traits?.addScopes.first {
                            Button("Add Server…") { draft = MCPServerDraft(); draft.scope = scope; problem = nil; adding = true }
                        }
                    }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(theme.spacing.l)
        }
        .frame(width: 640)
        .confirmationDialog("Remove \(confirming?.name ?? "server")?",
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            presenting: confirming) { row in
            Button("Remove Server", role: .destructive) { remove(row); detail = nil }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text(removeMessage(row))
        }
    }

    private var traits: ConnectorTraits? { model.connectors(of: id)?.traits }
    private var harness: String { model.harness(of: id).name }

    private var intro: String {
        let folder = model.mcpFolder(id).map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "this folder"
        return traits?.intro(folder) ?? ""
    }

    // MARK: List

    private func list(_ rows: [MCPRow]) -> some View {
        let active = rows.filter { !$0.isUnavailable }
        let inactive = rows.filter(\.isUnavailable)
        return List {
            Section {
                if active.isEmpty { Text("None.").foregroundStyle(.textSecondary) }
                ForEach(active) { row in line(row) }
            } header: {
                HStack {
                    Text("Active")
                    Spacer()
                    checkButton
                }
            }
            if !inactive.isEmpty {
                Section("Not active") {
                    ForEach(inactive) { row in line(row) }
                }
            }
        }
        .frame(minHeight: 360)
    }

    @ViewBuilder private var checkButton: some View {
        if let key = model.mcpKey(id), model.mcpChecking.contains(key) {
            ProgressView().controlSize(.small)
        } else {
            let at = model.mcpStatus(for: id)?.at
            Button("Refresh") { Task { await model.checkMCPStatus(id) } }
                .buttonStyle(.link).font(.ui(.caption))
                .help(at.map { "Status from " + $0.formatted(.relative(presentation: .named)) }
                      ?? "Start \(model.agentName(id)) briefly to connect to the servers (no message is sent)")
        }
    }

    private func line(_ row: MCPRow) -> some View {
        HStack(alignment: .center, spacing: theme.spacing.m) {
            Button { problem = nil; detail = row.name } label: {
                HStack(alignment: .center, spacing: theme.spacing.m) {
                    MCPStatusDot(state: row.status?.state)
                    VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                        Text(row.title).font(.ui(.body))
                        Text(caption(row)).font(.ui(.caption)).foregroundStyle(.textSecondary)
                            .lineLimit(2).truncationMode(.middle)
                    }
                    Spacer(minLength: theme.spacing.s)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(row.name)
            if busy == row.name {
                ProgressView().controlSize(.small)
            } else {
                signIn(row)
                menu(row)
            }
        }
        .padding(.vertical, theme.spacing.xs)
    }

    /// The ⋯ menu, like the desktop app's: Refresh Tools List, Disconnect, and Remove… for config servers.
    private func menu(_ row: MCPRow) -> some View {
        Menu {
            if row.status != nil {
                Button("Refresh Tools List") { Task { await model.refreshMCPServer(row.name, for: id) } }
            }
            if canDisconnect(row) {
                Button(row.status?.origin == .claudeAI ? "Disconnect on claude.ai…" : "Disconnect") { disconnect(row) }
            }
            Button("Details") { problem = nil; detail = row.name }
            if let scope = row.scope, traits?.removeScopes.contains(scope) == true {
                Hairline()
                Button("Remove…", role: .destructive) { confirming = row }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("More")
    }

    /// Connected, and signed in with OAuth (an HTTP or SSE server, or a claude.ai connector).
    private func canDisconnect(_ row: MCPRow) -> Bool {
        guard let status = row.status, status.state == .connected else { return false }
        if status.origin == .claudeAI { return !(status.address?.contains("api.anthropic.com") ?? false) }
        return status.signedIn ?? (status.address != nil)
    }

    private func detailHeader(_ row: MCPRow) -> some View {
        VStack(alignment: .leading, spacing: theme.spacing.xs) {
            Button { detail = nil; problem = nil } label: { Label("Connectors", systemImage: "chevron.left") }
                .buttonStyle(.link)
            HStack(alignment: .center, spacing: theme.spacing.m) {
                VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                    Text(row.title).font(.ui(.title2).weight(.semibold))
                    Text([row.kind, row.status?.host ?? row.place].compactMap { $0 }.joined(separator: " · "))
                        .font(.ui(.callout)).foregroundStyle(.textSecondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if busy == row.name { ProgressView().controlSize(.small) } else { signIn(row); menu(row) }
            }
        }
        .padding([.horizontal, .top], theme.spacing.l).padding(.bottom, theme.spacing.m)
    }

    /// "claude.ai connector · mcp.asana.com", "Design plugin · mcp.asana.com", "Local server · npx …", then state.
    private func caption(_ row: MCPRow) -> String {
        var parts = [row.kind]
        if let place = row.status?.host ?? row.place { parts.append(place) }
        if let signIn = model.mcpSignIn(row.name, for: id) {
            switch signIn.phase {
            case .starting: break
            case .waiting(_, let callback): parts.append(callback ? "waiting for the browser…" : "finish on claude.ai, then choose Done")
            case .failed(let why): parts.append(why)
            }
        } else if let state = model.connectorState(row, for: id) {
            parts.append(state)
        } else if row.notLoaded {
            parts.append("not loaded by \(harness)")
        }
        return parts.joined(separator: " · ")
    }

    /// Connect (ADR 0129, in the sheet since ADR 0131): the sign-in page opens in the browser.
    @ViewBuilder private func signIn(_ row: MCPRow) -> some View {
        switch model.mcpSignIn(row.name, for: id)?.phase {
        case .starting?:
            ProgressView().controlSize(.small)
        case .waiting(_, let callbackExpected)?:
            if !callbackExpected {
                Button("Done") { Task { await model.finishMCPSignIn(row.name, for: id) } }.controlSize(.small)
            }
            Button("Cancel") { Task { await model.cancelMCPSignIn(row.name, for: id) } }.controlSize(.small)
        case .failed?:
            Button("Retry") { Task { await model.signInMCP(row.name, for: id) } }.controlSize(.small)
        case nil:
            if row.status?.canSignIn == true {
                Button("Connect") { Task { await model.signInMCP(row.name, for: id) } }
                    .controlSize(.small)
                    .help("Opens the server's sign-in page in your browser")
            }
        }
    }

    private func removeMessage(_ row: MCPRow) -> String {
        switch row.scope {
        case .project: "It's removed from .mcp.json, which is shared with everyone who uses the repo."
        case .user: "It's removed for every folder."
        case .local: "It's removed for this folder."
        case nil: ""
        }
    }

    // MARK: Add

    private func scopeName(_ scope: MCPServer.Scope) -> String {
        switch scope {
        case .local: "Local: this folder, only you"
        case .project: "Project: \(traits?.projectFile ?? ""), shared"
        case .user: "User: every folder"
        }
    }

    private var form: some View {
        Form {
            TextField("Name", text: $draft.name, prompt: Text("github"))
            Picker("Scope", selection: $draft.scope) {
                ForEach(traits?.addScopes ?? [], id: \.self) { Text(scopeName($0)).tag($0) }
            }
            Picker("Type", selection: $draft.transport) {
                ForEach(traits?.transports ?? [], id: \.self) { Text($0 == .stdio ? "Command (stdio)" : $0.rawValue.uppercased()).tag($0) }
            }
            .pickerStyle(.segmented)
            if draft.transport == .stdio {
                TextField("Command", text: $draft.commandLine, prompt: Text("npx -y @modelcontextprotocol/server-github"))
                    .font(.ui(.body).monospaced())
                LabeledContent("Environment") {
                    TextEditor(text: $draft.pairs).font(.ui(.body).monospaced())
                        .frame(height: theme.controls.bar * 2.5)
                }
                Text("One KEY=value per line. Saved in \(harness)'s config as plain text.")
                    .font(.ui(.caption)).foregroundStyle(.textSecondary)
            } else {
                TextField("URL", text: $draft.url, prompt: Text("https://mcp.example.com/mcp"))
                LabeledContent("Headers") {
                    TextEditor(text: $draft.pairs).font(.ui(.body).monospaced())
                        .frame(height: theme.controls.bar * 2.5)
                }
                Text("One Name: value per line. Most servers need none: choose Connect after adding it.")
                    .font(.ui(.caption)).foregroundStyle(.textSecondary)
            }
        }
        .formStyle(.grouped)
        .frame(minHeight: 300)
    }

    private func add() {
        do {
            let config = try draft.config()
            run(.add(name: draft.trimmedName, config: config, scope: draft.scope), busy: "add") { adding = false }
        } catch {
            problem = error.description
        }
    }

    private func remove(_ row: MCPRow) {
        guard let scope = row.scope else { return }
        run(.remove(name: row.name, scope: scope), busy: row.name)
    }

    private func disconnect(_ row: MCPRow) {
        guard let status = row.status else { return }
        busy = row.name
        problem = nil
        Task {
            if let error = await model.disconnectMCP(status, for: id) {
                problem = "\(harness) said: " + error
            } else if status.origin == .claudeAI {
                problem = "claude.ai connectors are disconnected on claude.ai: choose Disconnect next to \(status.displayName) there, then Refresh here."
            }
            busy = nil
        }
    }

    private func run(_ command: MCPConfigCommand, busy key: String, then done: @escaping () -> Void = {}) {
        busy = key
        problem = nil
        Task {
            if let error = await model.runMCPConfig(command, for: id) {
                problem = "\(harness) said: " + error
            } else {
                done()
            }
            busy = nil
        }
    }
}
