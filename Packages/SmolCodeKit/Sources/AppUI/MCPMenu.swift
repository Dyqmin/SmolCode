import AppCore
import Layouts
import Runners
import SwiftUI

/// The Connectors button beside the composer's + (ADR 0133; before, a top-bar button, ADR 0093): the MCP servers
/// Claude can use in this Session, a switch each. Switches apply the next time Claude starts for the Session.
struct ConnectorsButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    @State private var open = false

    var body: some View {
        let limited = model.mcpSelection(for: id) != .all
        Button { open.toggle() } label: {
            Image(systemName: "powerplug")
                .overlay(alignment: .topTrailing) {
                    if limited {
                        Circle().fill(.tint).frame(width: 6, height: 6).offset(x: 4, y: -3)  // raw: a small "limited" mark
                    }
                }
        }
        .buttonStyle(WashButtonStyle(shape: .circle, size: theme.controls.composerSend - 2))  // raw: the composer's 36 pt
        .help(limited ? "Connectors: some are off in this Session" : "Connectors: the tools Claude can use")
        .accessibilityLabel("Connectors")
        .popover(isPresented: $open, arrowEdge: .top) {
            ConnectorsPopover(id: id, close: { open = false }).environment(model).themedPresentation(theme)
        }
    }
}

extension AppModel {
    /// The Session's connectors Claude can use (config, plugin, claude.ai), and how many more are off because they
    /// need a sign-in, failed or weren't loaded (ADR 0131).
    func visibleConnectors(for id: SessionID) -> (rows: [MCPRow], hidden: Int) {
        let all = MCPRow.rows(config: mcpServers(for: id), status: mcpStatus(for: id))
        let rows = all.filter { !$0.isUnavailable }
        return (rows, all.count - rows.count)
    }

    /// "5 of 6 on" for the Session card.
    func connectorSummary(for id: SessionID) -> String {
        let rows = visibleConnectors(for: id).rows
        let selection = mcpSelection(for: id)
        let on = rows.filter { selection.includes($0.name) }.count
        if rows.isEmpty { return mcpStatus(for: id) == nil ? "Not checked" : "None" }
        return on == rows.count ? "\(on) on" : "\(on) of \(rows.count) on"
    }
}

/// The switches, one per usable connector. In the popover and, expanded, in the Session card (ADR 0133).
struct ConnectorSwitches: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    var maxHeight: CGFloat = 420  // raw: about nine rows, then it scrolls

    var body: some View {
        let selection = model.mcpSelection(for: id)
        let rows = model.visibleConnectors(for: id).rows
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    MCPServerRow(row: row, on: selection.includes(row.name)) {
                        let next = selection.toggling(row.name, known: rows.map(\.name))
                        Task { await model.setMCPSelection(next, for: id) }
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        // An explicit height: a ScrollView has no ideal height of its own, so with only a cap the popover kept the
        // size it first measured when the rows changed.
        .frame(height: min(CGFloat(rows.count) * MCPServerRow.height(theme), maxHeight))
    }
}

/// Refresh: the status from the Session's running Claude, or from a short helper (ADR 0129). Formerly "Check".
struct ConnectorsRefreshButton: View {
    @Environment(AppModel.self) private var model
    let id: SessionID

    var body: some View {
        if let key = model.mcpKey(id), model.mcpChecking.contains(key) {
            ProgressView().controlSize(.small)
        } else {
            Button("Refresh") { Task { await model.checkMCPStatus(id) } }
                .buttonStyle(.wash)
                .help(model.mcpChangeIsPending(id) ? "Ask the Session's running Claude which connectors work"
                                                  : "Start Claude briefly to see which connectors work (no message is sent)")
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
        let configured = config.map { MCPRow(name: $0.name, config: $0, status: status?.status($0.name), checked: status?.coversFolder == true) }
        let others = (status?.servers ?? []).filter { s in !config.contains { $0.name == s.name } }
            .map { MCPRow(name: $0.name, config: nil, status: $0) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return configured + others
    }
}

/// The popover: what Connectors are, the switches, the folder default and the way to the sheet. Connectors that
/// need a sign-in or failed aren't listed: they're off, and the sheet is where they're connected (ADR 0131).
private struct ConnectorsPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    let close: () -> Void

    var body: some View {
        let selection = model.mcpSelection(for: id)
        let snapshot = model.mcpStatus(for: id)
        let (rows, hidden) = model.visibleConnectors(for: id)
        let folderDefault = model.mcpFolderDefault(for: id)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Connectors").font(.ui(.headline))
                    Spacer()
                    ConnectorsRefreshButton(id: id)
                }
                Text("Tools Claude can use in this Session, from MCP servers and claude.ai.")
                    .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Group {
                    if let snapshot {
                        Text("Status from \(snapshot.at, format: .relative(presentation: .named))")
                    } else {
                        Text("Status not known yet: Refresh, or send a message")
                    }
                }
                .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, theme.spacing.m).padding(.top, theme.spacing.xs)
            Divider().padding(.vertical, theme.spacing.xs)
            if rows.isEmpty {
                Text(snapshot == nil ? "Only connectors in this folder's config are known until the status is."
                                     : "No connectors Claude can use here.")
                    .font(.ui(size: theme.type.ui)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(theme.spacing.m)
            } else {
                ConnectorSwitches(id: id)
            }
            Divider().padding(.vertical, theme.spacing.xs)
            HStack(spacing: theme.spacing.s) {
                Button("All") { set(.all) }.buttonStyle(.wash).disabled(selection == .all)
                Button("None") { set(.none) }.buttonStyle(.wash).disabled(selection == .none)
                Spacer()
                Button("Manage…") { close(); model.mcpEditor = MCPEditorRequest(id: id) }.buttonStyle(.wash)
                    .help("Connect, disconnect, add or remove connectors, and their tools' permissions")
            }
            .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
            if selection != folderDefault, let folder = model.mcpFolder(id)?.lastPathComponent {
                Button("Use for New Sessions in \(folder)") { model.useMCPSelectionForNewSessions(id) }
                    .buttonStyle(.link).font(.ui(size: theme.type.uiCaption))
                    .help("New Sessions in this folder start with these switches. Other Sessions keep theirs.")
                    .padding(.horizontal, theme.spacing.m).padding(.bottom, theme.spacing.xs)
            }
            Text(footnote(selection, hidden: hidden))
                .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, theme.spacing.m).padding(.bottom, theme.spacing.s)
        }
        .padding(theme.spacing.s)
        .frame(width: 360)
        .task { await model.refreshMCPStatusIfRunning(id) }
    }

    private func footnote(_ selection: MCPSelection, hidden: Int) -> String {
        var parts: [String] = []
        if model.mcpChangeIsPending(id) {
            parts.append("Switches apply the next time Claude starts for this Session.")
        } else if case .only = selection {
            parts.append("This Session only. Plugin and claude.ai connectors are off in this older choice; switch one to update it.")
        } else {
            parts.append("Switches change this Session only.")
        }
        if hidden > 0 {
            parts.append(hidden == 1 ? "1 connector that needs a sign-in or failed is off: see Manage…"
                                     : "\(hidden) connectors that need a sign-in or failed are off: see Manage…")
        }
        return parts.joined(separator: " ")
    }

    private func set(_ selection: MCPSelection) { Task { await model.setMCPSelection(selection, for: id) } }
}

struct MCPServerRow: View {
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
