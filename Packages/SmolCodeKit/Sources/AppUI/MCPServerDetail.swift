import AppCore
import Runners
import SwiftUI

/// One server's page in the Connectors sheet (ADR 0132), like the desktop app's: what it is and where it runs,
/// then its tools in two groups, interactive and read-only, each with when the agent may use it.
struct MCPServerDetail: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    let id: SessionID
    let row: MCPRow
    private var harness: String { model.harness(of: id).name }
    private var defaultPolicy: (title: String, symbol: String) { model.connectors(of: id)?.traits.defaultPolicy ?? ("Default", "gearshape") }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.spacing.l) {
                overview
                tools
            }
            .padding(theme.spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 360, maxHeight: 520)  // raw: the sheet's list height, then it scrolls
    }

    // MARK: Overview

    private var overview: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: theme.spacing.l, verticalSpacing: theme.spacing.s) {
            if let place = row.status?.address ?? row.place {
                GridRow {
                    label("Address")
                    HStack(spacing: theme.spacing.xs) {
                        Text(place).font(.ui(.callout).monospaced()).textSelection(.enabled).lineLimit(2)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(place, forType: .string)
                        } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless).help("Copy")
                    }
                }
            }
            GridRow {
                label("Status")
                HStack(spacing: theme.spacing.xs) {
                    MCPStatusDot(state: row.status?.state)
                    Text(model.connectorState(row, for: id) ?? (row.notLoaded ? "Not loaded by \(harness) (\(model.connectors(of: id)?.traits.notLoaded ?? ""))" : "Not checked yet")).font(.ui(.callout))
                }
            }
            GridRow {
                label("From")
                Text(origin).font(.ui(.callout))
            }
            if let keys = row.config?.summary.keys, !keys.isEmpty {
                GridRow {
                    label(row.config?.transport == "stdio" ? "Environment" : "Headers")
                    Text(keys.joined(separator: ", ")).font(.ui(.callout).monospaced())
                }
            }
        }
    }

    private var origin: String {
        if let scope = row.config?.scope ?? (row.status?.origin == .config ? row.status?.scope.flatMap(MCPServer.Scope.init) : nil) {
            return switch scope {
            case .local: "Your config, for this folder only"
            case .project: "The repo's \(row.projectFile), shared with everyone who uses it"
            case .user: "Your config, for every folder"
            }
        }
        switch row.status?.origin {
        case .claudeAI?: return "Your claude.ai account (Settings › Connectors)"
        case .plugin?: return "The \(row.status?.pluginName ?? "") plugin"
        default: return row.status?.scope ?? "Unknown"
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.ui(.callout)).foregroundStyle(.textSecondary).gridColumnAlignment(.trailing)
    }

    // MARK: Tools

    @ViewBuilder private var tools: some View {
        let all = row.status?.tools ?? []
        if all.isEmpty {
            Text(row.status?.state == .connected ? "This server offers no tools."
                 : "Its tools show once it's connected.")
                .font(.ui(.callout)).foregroundStyle(.textSecondary)
        } else {
            VStack(alignment: .leading, spacing: theme.spacing.m) {
                Text(model.connectors(of: id)?.traits.policyNote ?? "")
                    .font(.ui(.callout)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
                group("Interactive tools", all.filter { !$0.readOnly })
                group("Read-only tools", all.filter(\.readOnly))
            }
        }
    }

    @ViewBuilder private func group(_ title: String, _ tools: [MCPTool]) -> some View {
        if !tools.isEmpty {
            let policies = Set(tools.map { model.mcpToolPolicy(row.name, $0.name, for: id) })
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(title).font(.ui(.headline))
                    Text("\(tools.count)").font(.ui(.callout)).foregroundStyle(.textTertiary)
                    Spacer()
                    PolicyMenu(policy: policies.count == 1 ? policies.first : nil, ask: defaultPolicy) { set($0, tools) }
                }
                .padding(.bottom, theme.spacing.s)
                VStack(spacing: 0) {
                    ForEach(tools) { tool in
                        HStack(alignment: .center, spacing: theme.spacing.m) {
                            VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                                Text(tool.name).font(.ui(.callout).monospaced())
                                if let d = tool.description, !d.isEmpty {
                                    Text(d).font(.ui(.caption)).foregroundStyle(.textSecondary).lineLimit(1)
                                }
                            }
                            .help(tool.description ?? tool.name)
                            Spacer(minLength: theme.spacing.m)
                            PolicyMenu(policy: model.mcpToolPolicy(row.name, tool.name, for: id), ask: defaultPolicy) { set($0, [tool]) }
                        }
                        .padding(.vertical, theme.spacing.s)
                        if tool.id != tools.last?.id { Hairline() }
                    }
                }
                .padding(.horizontal, theme.spacing.m)
                .background(RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
                    .fill(Color.primary.opacity(0.04)))
            }
        }
    }

    private func set(_ policy: MCPToolPolicy, _ tools: [MCPTool]) {
        Task { await model.setMCPToolPolicy(policy, server: row.name, tools: tools.map(\.name), for: id) }
    }

}

extension AppModel {
    /// What a server's status means, in words. Nil: it has none.
    func connectorState(_ row: MCPRow, for id: SessionID) -> String? {
        guard let status = row.status else { return nil }
        let harness = harness(of: id).name
        return switch status.state {
        case .connected: status.toolCount == 1 ? "Connected · 1 tool" : "Connected · \(status.toolCount) tools"
        case .needsAuth where !status.canSignIn: "Needs a sign-in, but its sign-in doesn't accept \(harness) (set a client ID in its config)"
        case .needsAuth: status.neverConnected ? "Not connected yet" : "Needs a sign-in"
        case .failed: status.error ?? "Failed"
        case .pending: "Connecting…"
        case .disabled where !mcpSelection(for: id).includes(row.name): "Switched off in this folder"
        case .disabled: "Disabled in \(harness)'s config"
        case .other(let raw): raw
        }
    }
}

/// The harness's default (`ask`) / Always allow / Blocked, like the desktop app's. `nil` shows "Mixed" (a group's tools differ).
private struct PolicyMenu: View {
    let policy: MCPToolPolicy?
    let ask: (title: String, symbol: String)
    let choose: (MCPToolPolicy) -> Void

    var body: some View {
        Menu {
            ForEach(MCPToolPolicy.allCases, id: \.self) { p in
                Button { choose(p) } label: { Label(title(p), systemImage: symbol(p)) }
            }
        } label: {
            Label(policy.map(title) ?? "Mixed", systemImage: policy.map(symbol) ?? "ellipsis.circle")
        }
        .menuStyle(.borderlessButton).fixedSize()
    }

    private func title(_ p: MCPToolPolicy) -> String {
        switch p {
        case .ask: ask.title
        case .allow: "Always allow"
        case .block: "Blocked"
        }
    }

    private func symbol(_ p: MCPToolPolicy) -> String {
        switch p {
        case .ask: ask.symbol
        case .allow: "checkmark.circle"
        case .block: "nosign"
        }
    }
}
