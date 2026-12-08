import AppCore
import Layouts
import Runners
import SwiftUI

/// Per-Session MCP (M2 step 31, ADRs 0093, 0129): a header button opening a popover with every server the
/// folder has (config files, plugins, claude.ai connectors), its last known status, a sign-in where it needs
/// one, and a switch. Switches apply the next time Claude starts for the Session.
struct MCPMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    @State private var open = false

    var body: some View {
        let selection = model.mcpSelection(for: id)
        Button { open.toggle() } label: {
            Label("MCP Servers", systemImage: "powerplug").labelStyle(.iconOnly)
                .overlay(alignment: .topTrailing) {
                    if selection != .all {
                        Circle().fill(.secondary).frame(width: 5, height: 5).offset(x: 5, y: -4)  // raw: a small "limited" mark
                    }
                }
        }
        .buttonStyle(.chrome(on: open))
        .help(help(selection))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            MCPPopover(id: id, close: { open = false }).environment(model).themedPresentation(theme)
        }
    }

    private func help(_ selection: MCPSelection) -> String {
        switch selection {
        case .all: "MCP servers: all (the CLI's default)"
        case .none: "MCP servers: none for this Session"
        case .only(let n): "MCP servers for this Session: " + n.joined(separator: ", ")
        case .excluding(let n): "MCP servers switched off for this Session: " + n.joined(separator: ", ")
        }
    }
}

/// One row of the popover: what the config files say, merged with what the last status said.
struct MCPRow: Identifiable, Equatable {
    enum Group: Int, CaseIterable {
        case folder, plugins, claudeAI, other
        var title: String {
            switch self {
            case .folder: "Configured"
            case .plugins: "Plugins"
            case .claudeAI: "claude.ai connectors"
            case .other: "Other"
            }
        }
    }
    var name: String
    var group: Group
    /// The config scope (`user`, `local`, `project`), if the server is in a config file.
    var scope: String?
    var status: MCPServerStatus?
    var id: String { name }

    /// The name without its kind's prefix (`plugin:design:asana` → `design:asana`, `claude.ai Slack` → `Slack`).
    var shortName: String {
        switch group {
        case .plugins where name.hasPrefix("plugin:"): String(name.dropFirst("plugin:".count))
        case .claudeAI where name.hasPrefix("claude.ai "): String(name.dropFirst("claude.ai ".count))
        default: name
        }
    }

    static func rows(config: [MCPServer], status: MCPStatusSnapshot?) -> [MCPRow] {
        var rows = config.map { s in
            MCPRow(name: s.name, group: .folder, scope: s.scope.rawValue, status: status?.status(s.name))
        }
        for s in status?.servers ?? [] where !rows.contains(where: { $0.name == s.name }) {
            let group: Group = switch s.origin {
            case .config: .folder
            case .plugin: .plugins
            case .claudeAI: .claudeAI
            case .other: .other
            }
            rows.append(MCPRow(name: s.name, group: group, scope: s.scope, status: s))
        }
        return rows
    }
}

private struct MCPPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    let close: () -> Void

    var body: some View {
        let selection = model.mcpSelection(for: id)
        let snapshot = model.mcpStatus(for: id)
        let rows = MCPRow.rows(config: model.mcpServers(for: id), status: snapshot)
        VStack(alignment: .leading, spacing: 0) {
            statusHeader(snapshot)
            Divider().padding(.vertical, theme.spacing.xs)
            if rows.isEmpty {
                Text(snapshot == nil ? "No MCP servers in this folder's config. Check to see plugin servers and claude.ai connectors too."
                                     : "No MCP servers for this folder.")
                    .font(.ui(size: theme.type.ui)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(theme.spacing.m)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(MCPRow.Group.allCases, id: \.self) { group in
                            let members = rows.filter { $0.group == group }
                            if !members.isEmpty {
                                Text(group.title).font(.ui(size: theme.type.uiCaption)).foregroundStyle(.tertiary)
                                    .padding(.horizontal, theme.spacing.m).padding(.top, theme.spacing.s)
                                ForEach(members) { row in
                                    MCPServerRow(id: id, row: row, on: selection.includes(row.name)) {
                                        set(selection.toggling(row.name, known: rows.map(\.name)))
                                    }
                                }
                            }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 420)  // raw: about ten rows, then it scrolls
            }
            Divider().padding(.vertical, theme.spacing.xs)
            HStack(spacing: theme.spacing.s) {
                Button("All") { set(.all) }.buttonStyle(.wash).disabled(selection == .all)
                Button("None") { set(.none) }.buttonStyle(.wash).disabled(selection == .none)
                Spacer()
                Button("Edit Servers…") { close(); model.mcpEditor = MCPEditorRequest(id: id) }.buttonStyle(.wash)
            }
            .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
            Text(footnote(selection))
                .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, theme.spacing.m).padding(.bottom, theme.spacing.s)
        }
        .padding(theme.spacing.s)
        .frame(width: 380)
        .task { await model.refreshMCPStatusIfRunning(id) }
    }

    @ViewBuilder private func statusHeader(_ snapshot: MCPStatusSnapshot?) -> some View {
        let checking = model.mcpKey(id).map { model.mcpChecking.contains($0) } ?? false
        HStack(spacing: theme.spacing.s) {
            Group {
                if let snapshot {
                    Text("Status from \(snapshot.at, format: .relative(presentation: .named))")
                } else {
                    Text("Status not checked yet")
                }
            }
            .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.secondary)
            Spacer()
            if checking {
                ProgressView().controlSize(.small)
            } else {
                Button("Check") { Task { await model.checkMCPStatus(id) } }
                    .buttonStyle(.wash)
                    .help(model.mcpChangeIsPending(id) ? "Ask the Session's running Claude"
                                                      : "Start Claude briefly to connect to the servers (no message is sent)")
            }
        }
        .padding(.horizontal, theme.spacing.m).padding(.top, theme.spacing.xs)
    }

    private func footnote(_ selection: MCPSelection) -> String {
        if model.mcpChangeIsPending(id) { return "Switches apply the next time Claude starts for this Session." }
        if case .only = selection { return "For this Session only. Plugin servers and claude.ai connectors are off in this older choice; switch one to update it." }
        return "For this Session only. A server switched off still connects, but Claude can't use its tools."
    }

    private func set(_ selection: MCPSelection) { Task { await model.setMCPSelection(selection, for: id) } }
}

private struct MCPServerRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    let row: MCPRow
    let on: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: theme.spacing.s) {
            MCPStatusDot(state: row.status?.state)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.shortName).font(.uiMono(size: theme.type.ui)).foregroundStyle(on ? .primary : .secondary)
                    .lineLimit(1).truncationMode(.middle)
                Text(caption).font(.ui(size: theme.type.uiCaption)).foregroundStyle(.tertiary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .help(row.name)
            Spacer(minLength: theme.spacing.s)
            signIn
            Toggle("Use \(row.name)", isOn: Binding(get: { on }, set: { _ in toggle() }))
                .toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
        .padding(.horizontal, theme.spacing.m)
        .frame(minHeight: theme.controls.bar + theme.spacing.ml)
    }

    private var caption: String {
        if case .failed(let why)? = model.mcpSignIn(row.name, for: id)?.phase { return why }
        if case .waiting(_, let callback)? = model.mcpSignIn(row.name, for: id)?.phase {
            return callback ? "Waiting for the browser…" : "Finish on claude.ai, then choose Done"
        }
        let scope = row.group == .folder ? row.scope : nil
        guard let status = row.status else { return scope ?? "" }
        let state: String = switch status.state {
        case .connected: status.toolCount == 1 ? "1 tool" : "\(status.toolCount) tools"
        case .needsAuth: status.canSignIn ? "Needs sign-in" : "Needs sign-in; its auth server takes no new clients"
        case .failed: status.error ?? "Failed"
        case .pending: "Connecting…"
        case .disabled: "Disabled in Claude Code's config"
        case .other(let raw): raw
        }
        return [scope, state].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private var signIn: some View {
        switch model.mcpSignIn(row.name, for: id)?.phase {
        case .starting?:
            ProgressView().controlSize(.small)
        case .waiting(_, let callbackExpected)?:
            if !callbackExpected {
                Button("Done") { Task { await model.finishMCPSignIn(row.name, for: id) } }.buttonStyle(.wash)
            }
            Button("Cancel") { Task { await model.cancelMCPSignIn(row.name, for: id) } }.buttonStyle(.wash)
        case .failed?:
            Button("Retry") { Task { await model.signInMCP(row.name, for: id) } }.buttonStyle(.wash)
        case nil:
            if row.status?.canSignIn == true {
                Button("Sign In") { Task { await model.signInMCP(row.name, for: id) } }
                    .buttonStyle(.wash)
                    .help("Opens the server's sign-in page in your browser")
            }
        }
    }
}

/// A server's status as a small dot: connected green, needs sign-in amber, failed red, connecting gray,
/// unknown or disabled hollow. Static: no pulse (principle 5).
struct MCPStatusDot: View {
    let state: MCPServerStatus.State?

    var body: some View {
        Group {
            if let color {
                Circle().fill(color)
            } else {
                Circle().strokeBorder(ThemeColor.idle.color, lineWidth: 1)
            }
        }
        .frame(width: 7, height: 7)  // raw: the row's dot, like the search rows
        .accessibilityLabel(label)
    }

    private var color: Color? {
        switch state {
        case .connected?: ThemeColor.success.color
        case .needsAuth?: ThemeColor.needsYou.color
        case .failed?: ThemeColor.error.color
        case .pending?: ThemeColor.working.color
        case .disabled?, .other?, nil: nil
        }
    }

    private var label: String {
        switch state {
        case .connected?: "Connected"
        case .needsAuth?: "Needs sign-in"
        case .failed?: "Failed"
        case .pending?: "Connecting"
        case .disabled?: "Disabled"
        case .other(let raw)?: raw
        case nil: "Status unknown"
        }
    }
}
