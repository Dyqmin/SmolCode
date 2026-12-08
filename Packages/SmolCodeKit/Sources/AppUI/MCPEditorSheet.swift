import AppCore
import Runners
import SwiftUI

/// Opens the MCP servers editor for a Session.
struct MCPEditorRequest: Identifiable, Equatable { let id: SessionID }

/// The MCP servers editor (`/mcp`, the MCP popover's Edit Servers…; ADR 0130). It reads the config files
/// like the popover does; adding, removing and signing out run `claude mcp …`, so the CLI writes its own
/// config and the app never does (principle 2).
struct MCPEditorSheet: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: SessionID
    @State private var adding = false
    @State private var draft = MCPServerDraft()
    @State private var problem: String?
    @State private var busy: String?
    @State private var confirming: MCPServer?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("MCP Servers").font(.ui(.title3).weight(.semibold)).padding([.horizontal, .top], theme.spacing.l)
            Text(intro).font(.ui(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, theme.spacing.l).padding(.top, theme.spacing.xs).padding(.bottom, theme.spacing.m)
            Divider()
            if adding {
                form
            } else {
                let rows = MCPRow.rows(config: model.mcpServers(for: id), status: model.mcpStatus(for: id))
                let active = rows.filter { !$0.isUnavailable }
                let inactive = rows.filter(\.isUnavailable)
                List {
                    Section {
                        if active.isEmpty { Text("None.").foregroundStyle(.secondary) }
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
                .frame(minHeight: 300)
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.ui(.callout)).foregroundStyle(.secondary)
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
                    Button("Add Server…") { draft = MCPServerDraft(); problem = nil; adding = true }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(theme.spacing.l)
        }
        .frame(width: 600)
        .confirmationDialog("Remove \(confirming?.name ?? "server")?",
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            presenting: confirming) { server in
            Button("Remove Server", role: .destructive) { remove(server) }
            Button("Cancel", role: .cancel) {}
        } message: { server in
            Text(removeMessage(server))
        }
    }

    private var intro: String {
        let folder = model.mcpFolder(id).map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "this folder"
        return "Servers Claude Code loads in \(folder). Changes are made by Claude Code (claude mcp) and apply to every Session that starts afterwards, here and in the terminal."
    }

    // MARK: List

    @ViewBuilder private var checkButton: some View {
        if let key = model.mcpKey(id), model.mcpChecking.contains(key) {
            ProgressView().controlSize(.small)
        } else {
            let at = model.mcpStatus(for: id)?.at
            Button(at == nil ? "Check Status" : "Check Again") { Task { await model.checkMCPStatus(id) } }
                .buttonStyle(.link).font(.ui(.caption))
                .help(at.map { "Status from " + $0.formatted(.relative(presentation: .named)) }
                      ?? "Start Claude briefly to connect to the servers (no message is sent)")
        }
    }

    private func line(_ row: MCPRow) -> some View {
        HStack(alignment: .center, spacing: theme.spacing.m) {
            MCPStatusDot(state: row.status?.state)
            VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                Text(row.title).font(.ui(.body))
                Text(caption(row)).font(.ui(.caption)).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle)
            }
            .help(row.name)
            Spacer()
            if busy == row.name {
                ProgressView().controlSize(.small)
            } else {
                signIn(row)
                if let server = row.config {
                    if server.transport != "stdio", row.status?.state != .needsAuth {
                        Button("Sign Out") { run(.logout(name: server.name), busy: server.name) }
                            .controlSize(.small)
                            .help("Forget the server's stored sign-in (claude mcp logout)")
                    }
                    Button("Remove…") { confirming = server }.controlSize(.small)
                }
            }
        }
        .padding(.vertical, theme.spacing.xs)
    }

    /// "claude.ai connector", "Design plugin · mcp.asana.com", "Local server · npx …", then what's wrong.
    private func caption(_ row: MCPRow) -> String {
        var parts = [row.kind]
        if let place = row.place { parts.append(place) }
        if let signIn = model.mcpSignIn(row.name, for: id) {
            switch signIn.phase {
            case .starting: break
            case .waiting(_, let callback): parts.append(callback ? "waiting for the browser…" : "finish on claude.ai, then choose Done")
            case .failed(let why): parts.append(why)
            }
        } else if let status = row.status {
            switch status.state {
            case .connected: parts.append(status.toolCount == 1 ? "1 tool" : "\(status.toolCount) tools")
            case .needsAuth where !status.canSignIn: parts.append("its sign-in doesn't accept Claude Code; set a client ID in its config")
            case .failed: parts.append(status.error ?? "failed")
            case .pending: parts.append("connecting…")
            case .disabled: parts.append("disabled in Claude Code's config")
            default: break
            }
        }
        if let config = row.config, !config.summary.keys.isEmpty {
            parts.append((config.transport == "stdio" ? "environment: " : "headers: ") + config.summary.keys.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }

    /// Connect (ADR 0129, moved here by ADR 0131): the sign-in page opens in the browser.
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

    private func removeMessage(_ server: MCPServer) -> String {
        switch server.scope {
        case .project: "It's removed from .mcp.json, which is shared with everyone who uses the repo."
        case .user: "It's removed for every folder."
        case .local: "It's removed for this folder."
        }
    }

    // MARK: Add

    private var form: some View {
        Form {
            TextField("Name", text: $draft.name, prompt: Text("github"))
            Picker("Scope", selection: $draft.scope) {
                Text("Local: this folder, only you").tag(MCPServer.Scope.local)
                Text("Project: .mcp.json, shared").tag(MCPServer.Scope.project)
                Text("User: every folder").tag(MCPServer.Scope.user)
            }
            Picker("Type", selection: $draft.transport) {
                Text("Command (stdio)").tag(MCPServerDraft.Transport.stdio)
                Text("HTTP").tag(MCPServerDraft.Transport.http)
                Text("SSE").tag(MCPServerDraft.Transport.sse)
            }
            .pickerStyle(.segmented)
            if draft.transport == .stdio {
                TextField("Command", text: $draft.commandLine, prompt: Text("npx -y @modelcontextprotocol/server-github"))
                    .font(.ui(.body).monospaced())
                LabeledContent("Environment") {
                    TextEditor(text: $draft.pairs).font(.ui(.body).monospaced())
                        .frame(height: theme.controls.bar * 2.5)
                }
                Text("One KEY=value per line. Saved in Claude Code's config as plain text.")
                    .font(.ui(.caption)).foregroundStyle(.secondary)
            } else {
                TextField("URL", text: $draft.url, prompt: Text("https://mcp.example.com/mcp"))
                LabeledContent("Headers") {
                    TextEditor(text: $draft.pairs).font(.ui(.body).monospaced())
                        .frame(height: theme.controls.bar * 2.5)
                }
                Text("One Name: value per line. Most servers need none: use Sign In from the MCP menu after adding it.")
                    .font(.ui(.caption)).foregroundStyle(.secondary)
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

    private func remove(_ server: MCPServer) {
        run(.remove(name: server.name, scope: server.scope), busy: server.name)
    }

    private func run(_ command: MCPConfigCommand, busy key: String, then done: @escaping () -> Void = {}) {
        busy = key
        problem = nil
        Task {
            if let error = await model.runMCPConfig(command, for: id) {
                problem = "Claude Code said: " + error
            } else {
                done()
            }
            busy = nil
        }
    }
}
