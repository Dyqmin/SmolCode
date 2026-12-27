import AppCore
import Layouts
import Runners
import SwiftUI

extension AppModel {
    /// The Session's connectors its agent can use (config, plugin, claude.ai), and how many more are off because they
    /// need a sign-in, failed or weren't loaded (ADR 0131).
    func visibleConnectors(for id: SessionID) -> (rows: [MCPRow], hidden: Int) {
        let all = connectorRows(for: id)
        let rows = all.filter { !$0.isUnavailable }
        return (rows, all.count - rows.count)
    }

    /// Every server known for the Session's folder.
    func connectorRows(for id: SessionID) -> [MCPRow] {
        MCPRow.rows(config: mcpServers(for: id), status: mcpStatus(for: id), projectFile: connectors(of: id)?.traits.projectFile ?? "")
    }

    /// "6 connectors", "4 of 6 connectors" for the Session card's chip (ADR 0136).
    func connectorSummary(for id: SessionID) -> String {
        let rows = visibleConnectors(for: id).rows
        let selection = mcpSelection(for: id)
        let on = rows.filter { selection.includes($0.name) }.count
        if rows.isEmpty { return mcpStatus(for: id) == nil ? "Connectors" : "No connectors" }
        let noun = rows.count == 1 ? "connector" : "connectors"
        return on == rows.count ? "\(on) \(noun)" : "\(on) of \(rows.count) \(noun)"
    }
}

/// The switches, one per usable connector, in the Connectors chip's popover (ADRs 0133–0136).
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

/// Refresh: the status from the Session's running process, or from a short helper (ADR 0129). Formerly "Check".
struct ConnectorsRefreshButton: View {
    @Environment(AppModel.self) private var model
    let id: SessionID

    var body: some View {
        if let key = model.mcpKey(id), model.mcpChecking.contains(key) {
            ProgressView().controlSize(.small)
        } else {
            Button("Refresh") { Task { await model.checkMCPStatus(id) } }
                .buttonStyle(.wash)
                .help(model.mcpChangeIsPending(id) ? "Ask the Session's running \(model.agentName(id)) which connectors work"
                                                  : "Start \(model.agentName(id)) briefly to see which connectors work (no message is sent)")
        }
    }
}

/// One row of the popover or the editor: what the config files say, merged with what the last status said.
struct MCPRow: Identifiable, Equatable {
    var name: String
    /// The config server's definition, if it's in a config file.
    var config: MCPServer?
    var status: MCPServerStatus?
    /// The file of a repo's own servers, by its harness.
    var projectFile = ".mcp.json"
    var id: String { name }

    var title: String { status?.displayName ?? name }

    /// The config it's in. Without that one read (Codex's isn't after a restart, until Refresh), the last status still says.
    var scope: MCPServer.Scope? {
        config?.scope ?? (status?.origin == .config ? status?.scope.flatMap(MCPServer.Scope.init) : nil)
    }

    /// Where it comes from, the way the desktop app says it.
    var kind: String {
        if let scope {
            return switch scope {
            case .local: "Local server"
            case .project: "Project server (\(projectFile))"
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

    /// Whether a status was checked; a config server missing from it wasn't loaded.
    var checked = false

    /// Unavailable per the last status: needs a sign-in, failed, or (a config server) not loaded at all.
    var isUnavailable: Bool { status?.isUnavailable == true || notLoaded }

    /// A config server the checked status doesn't list: the harness didn't load it (for example rejected in a
    /// settings file we didn't read, or waiting for approval).
    var notLoaded: Bool { checked && config != nil && status == nil }

    /// Config servers first (as configured), then the rest by name.
    static func rows(config: [MCPServer], status: MCPStatusSnapshot?, projectFile: String = ".mcp.json") -> [MCPRow] {
        let configured = config.map { MCPRow(name: $0.name, config: $0, status: status?.status($0.name), projectFile: projectFile, checked: status?.coversFolder == true) }
        let others = (status?.servers ?? []).filter { s in !config.contains { $0.name == s.name } }
            .map { MCPRow(name: $0.name, config: nil, status: $0, projectFile: projectFile) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return configured + others
    }
}

/// The Connectors chip's popover in the Session card (ADRs 0134–0136): the folder's switches, then Refresh and
/// Manage…, and what's off and why. The only place Connectors are switched (with the sheet, `/mcp`).
struct ConnectorsPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID

    var body: some View {
        let snapshot = model.mcpStatus(for: id)
        let (rows, hidden) = model.visibleConnectors(for: id)
        VStack(alignment: .leading, spacing: theme.spacing.xs) {
            if rows.isEmpty {
                Text(snapshot == nil ? model.connectors(of: id)?.traits.beforeStatus ?? ""
                                     : "No connectors \(model.agentName(id)) can use here.")
                    .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, theme.spacing.s)
            } else {
                ConnectorSwitches(id: id)
            }
            HStack(spacing: theme.spacing.s) {
                ConnectorsRefreshButton(id: id)
                Spacer()
                Button("Manage…") { model.mcpEditor = MCPEditorRequest(id: id) }.buttonStyle(.wash)
                    .help("Connect, disconnect, add or remove connectors, and their tools' permissions")
            }
            .padding(.horizontal, theme.spacing.s)
            Text(footnote(snapshot, hidden: hidden))
                .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, theme.spacing.s)
        }
        .task { await model.refreshMCPStatusIfRunning(id) }
    }

    private func footnote(_ snapshot: MCPStatusSnapshot?, hidden: Int) -> String {
        var parts: [String] = []
        if let snapshot { parts.append("Status from " + snapshot.at.formatted(.relative(presentation: .named)) + ".") }
        let folder = model.mcpFolder(id)?.lastPathComponent ?? "this folder"
        parts.append("Switches apply to every Session in \(folder)" + (model.mcpChangeIsPending(id) ? ", when \(model.agentName(id)) next starts." : "."))
        if hidden > 0 {
            parts.append(hidden == 1 ? "1 more needs a sign-in or failed: see Manage…"
                                     : "\(hidden) more need a sign-in or failed: see Manage…")
        }
        return parts.joined(separator: " ")
    }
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
                Text(row.title).font(.ui(size: theme.type.ui)).foregroundStyle(on ? .textPrimary : .textSecondary)
                    .lineLimit(1).truncationMode(.middle)
                Text(caption).font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textTertiary).lineLimit(1)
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
