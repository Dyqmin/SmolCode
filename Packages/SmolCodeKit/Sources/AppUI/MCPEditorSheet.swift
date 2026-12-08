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
        let servers = model.mcpServers(for: id)
        let managed = (model.mcpStatus(for: id)?.servers ?? []).filter { s in !servers.contains { $0.name == s.name } }
        VStack(alignment: .leading, spacing: 0) {
            Text("MCP Servers").font(.ui(.title3).weight(.semibold)).padding([.horizontal, .top], theme.spacing.l)
            Text(intro).font(.ui(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, theme.spacing.l).padding(.top, theme.spacing.xs).padding(.bottom, theme.spacing.m)
            Divider()
            if adding {
                form
            } else {
                List {
                    Section("Configured") {
                        if servers.isEmpty {
                            Text("None yet.").foregroundStyle(.secondary)
                        }
                        ForEach(servers) { server in line(server) }
                    }
                    if !managed.isEmpty {
                        Section("Plugins and claude.ai") {
                            ForEach(managed) { status in managedLine(status) }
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

    private func line(_ server: MCPServer) -> some View {
        let summary = server.summary
        let status = model.mcpStatus(for: id)?.status(server.name)
        return HStack(alignment: .firstTextBaseline, spacing: theme.spacing.m) {
            MCPStatusDot(state: status?.state)
            VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                Text(server.name).font(.uiMono(size: theme.type.ui))
                Text(summary.target).font(.ui(.caption).monospaced()).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                Text(details(server, keys: summary.keys)).font(.ui(.caption)).foregroundStyle(.tertiary)
            }
            Spacer()
            if busy == server.name {
                ProgressView().controlSize(.small)
            } else {
                if server.transport != "stdio" {
                    Button("Sign Out") { run(.logout(name: server.name), busy: server.name) }
                        .controlSize(.small)
                        .help("Forget the server's stored sign-in (claude mcp logout)")
                }
                Button("Remove…") { confirming = server }.controlSize(.small)
            }
        }
        .padding(.vertical, theme.spacing.xs)
    }

    private func details(_ server: MCPServer, keys: [String]) -> String {
        let scope = switch server.scope {
        case .local: "Local: this folder, only you"
        case .project: "Project: .mcp.json, shared with the repo"
        case .user: "User: every folder"
        }
        let what = server.transport == "stdio" ? "environment" : "headers"
        return keys.isEmpty ? scope : scope + " · " + what + ": " + keys.joined(separator: ", ")
    }

    private func managedLine(_ status: MCPServerStatus) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.spacing.m) {
            MCPStatusDot(state: status.state)
            VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                Text(status.name).font(.uiMono(size: theme.type.ui))
                Text(status.origin == .claudeAI ? "Managed on claude.ai (Settings › Connectors)" : "Comes with its plugin; manage it with the plugin")
                    .font(.ui(.caption)).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, theme.spacing.xs)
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
