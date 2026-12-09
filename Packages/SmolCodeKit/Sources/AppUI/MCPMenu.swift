import AppCore
import Layouts
import Runners
import SwiftUI

/// Per-Session MCP (M2 step 31, ADRs 0093, 0129, 0131): a header button opening a popover with the servers
/// Claude can use in the folder (config files, plugins, claude.ai connectors), their last known status and a
/// switch each. Switches apply the next time Claude starts for the Session.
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

/// One row of the popover or the editor: what the config files say, merged with what the last status said.
struct MCPRow: Identifiable, Equatable {
    var name: String
    /// The config server's definition, if it's in a config file.
    var config: MCPServer?
    var status: MCPServerStatus?
    var id: String { name }

    var title: String { status?.displayName ?? name }

    /// Where it comes from, the way the desktop app says it.
    var kind: String {
        if let config {
            return switch config.scope {
            case .local: "Local server"
            case .project: "Project server (.mcp.json)"
            case .user: "User server"
            }
        }
        switch status?.origin {
        case .claudeAI?: return "claude.ai connector"
        case .plugin?: return (status?.pluginName).map { "\($0) plugin" } ?? "Plugin server"
        default: return status?.scope ?? "Server"
        }
    }

    /// Where it runs: the URL's host, or the command.
    var place: String? {
        if let config { return config.summary.target.isEmpty ? nil : config.summary.target }
        return status?.host
    }

    /// Whether a status was checked; a config server missing from it wasn't loaded by Claude Code.
    var checked = false

    /// Unavailable per the last status: needs a sign-in, failed, or (a config server) not loaded at all.
    var isUnavailable: Bool { status?.isUnavailable == true || notLoaded }

    /// A config server the checked status doesn't list: Claude Code didn't load it (for example rejected in a
    /// settings file we didn't read, or waiting for approval).
    var notLoaded: Bool { checked && config != nil && status == nil }

    /// Config servers first (as configured), then the rest by name.
    static func rows(config: [MCPServer], status: MCPStatusSnapshot?) -> [MCPRow] {
        let configured = config.map { MCPRow(name: $0.name, config: $0, status: status?.status($0.name), checked: status != nil) }
        let others = (status?.servers ?? []).filter { s in !config.contains { $0.name == s.name } }
            .map { MCPRow(name: $0.name, config: nil, status: $0) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return configured + others
    }
}

/// The servers Claude can use in this Session, each with a switch (ADR 0131). Servers that need a sign-in or
/// failed aren't listed: they're off, and the MCP Servers sheet is where they're connected.
private struct MCPPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    let close: () -> Void

    var body: some View {
        let selection = model.mcpSelection(for: id)
        let snapshot = model.mcpStatus(for: id)
        let all = MCPRow.rows(config: model.mcpServers(for: id), status: snapshot)
        let rows = all.filter { !$0.isUnavailable }
        let hidden = all.count - rows.count
        VStack(alignment: .leading, spacing: 0) {
            statusHeader(snapshot)
            Divider().padding(.vertical, theme.spacing.xs)
            if rows.isEmpty {
                Text(snapshot == nil ? "No MCP servers in this folder's config. Check to see plugin servers and claude.ai connectors too."
                                     : "No MCP servers Claude can use here.")
                    .font(.ui(size: theme.type.ui)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(theme.spacing.m)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            MCPServerRow(row: row, on: selection.includes(row.name)) {
                                set(selection.toggling(row.name, known: rows.map(\.name)))
                            }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                // An explicit height: a ScrollView has no ideal height of its own, so with only a cap the popover
                // kept the size it first measured when the rows changed (after Check, or on reopening).
                .frame(height: min(CGFloat(rows.count) * MCPServerRow.height(theme), 420))  // raw: about nine rows, then it scrolls
            }
            Divider().padding(.vertical, theme.spacing.xs)
            HStack(spacing: theme.spacing.s) {
                Button("All") { set(.all) }.buttonStyle(.wash).disabled(selection == .all)
                Button("None") { set(.none) }.buttonStyle(.wash).disabled(selection == .none)
                Spacer()
                Button("Edit Servers…") { close(); model.mcpEditor = MCPEditorRequest(id: id) }.buttonStyle(.wash)
            }
            .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
            Text(footnote(selection, hidden: hidden))
                .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, theme.spacing.m).padding(.bottom, theme.spacing.s)
        }
        .padding(theme.spacing.s)
        .frame(width: 360)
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

    private func footnote(_ selection: MCPSelection, hidden: Int) -> String {
        var parts: [String] = []
        if model.mcpChangeIsPending(id) {
            parts.append("Switches apply the next time Claude starts for this Session.")
        } else if case .only = selection {
            parts.append("For this Session only. Plugin servers and claude.ai connectors are off in this older choice; switch one to update it.")
        } else {
            parts.append("For this Session only.")
        }
        if hidden > 0 {
            parts.append(hidden == 1 ? "1 server that needs a sign-in or failed is off; see Edit Servers…"
                                     : "\(hidden) servers that need a sign-in or failed are off; see Edit Servers…")
        }
        return parts.joined(separator: " ")
    }

    private func set(_ selection: MCPSelection) { Task { await model.setMCPSelection(selection, for: id) } }
}

private struct MCPServerRow: View {
    /// Every row is this tall (one-line name and caption), so the list's height is known before it's drawn.
    static func height(_ theme: Theme) -> CGFloat { theme.controls.bar + theme.spacing.ml }

    @Environment(\.theme) private var theme
    let row: MCPRow
    let on: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: theme.spacing.s) {
            MCPStatusDot(state: row.status?.state)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.title).font(.ui(size: theme.type.ui)).foregroundStyle(on ? .primary : .secondary)
                    .lineLimit(1).truncationMode(.middle)
                Text(caption).font(.ui(size: theme.type.uiCaption)).foregroundStyle(.tertiary).lineLimit(1)
            }
            .help(row.name)
            Spacer(minLength: theme.spacing.s)
            Toggle("Use \(row.title)", isOn: Binding(get: { on }, set: { _ in toggle() }))
                .toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
        .padding(.horizontal, theme.spacing.m)
        .frame(height: Self.height(theme))
    }

    private var caption: String {
        var parts = [row.kind]
        switch row.status?.state {
        case .connected?: parts.append(row.status!.toolCount == 1 ? "1 tool" : "\(row.status!.toolCount) tools")
        case .pending?: parts.append("connecting…")
        default: break
        }
        return parts.joined(separator: " · ")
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
