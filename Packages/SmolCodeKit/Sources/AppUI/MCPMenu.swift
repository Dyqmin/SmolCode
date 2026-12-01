import AppCore
import Layouts
import Runners
import SwiftUI

/// Per-Session MCP (M2 step 31, ADR 0093): a header button opening a popover with a switch per configured
/// server. All on adds no flags (plugin servers included); anything else runs with `--strict-mcp-config`.
/// Changes apply the next time Claude starts for the Session.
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
        .popover(isPresented: $open, arrowEdge: .bottom) { MCPPopover(id: id).themedPresentation(theme) }
    }

    private func help(_ selection: MCPSelection) -> String {
        switch selection {
        case .all: "MCP servers: all configured (the CLI's default)"
        case .none: "MCP servers: none for this Session"
        case .only(let n): "MCP servers for this Session: " + n.joined(separator: ", ")
        }
    }
}

/// The servers with a switch each, then where the change applies.
private struct MCPPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID

    var body: some View {
        let selection = model.mcpSelection(for: id)
        let servers = model.mcpServers(for: id)
        VStack(alignment: .leading, spacing: 0) {
            if servers.isEmpty {
                Text("No MCP servers are configured for this folder.")
                    .font(.ui(size: theme.type.ui)).foregroundStyle(.secondary)
                    .padding(theme.spacing.m)
            }
            ForEach(servers) { server in
                let on = isOn(server.name, selection)
                HStack(spacing: theme.spacing.m) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(server.name).font(.uiMono(size: theme.type.ui)).foregroundStyle(on ? .primary : .secondary)
                        Text(server.scope.rawValue).font(.ui(size: theme.type.uiCaption)).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: theme.spacing.m)
                    Toggle("Use \(server.name)", isOn: Binding(get: { on }, set: { _ in toggle(server.name, in: selection, all: servers) }))
                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
                .padding(.horizontal, theme.spacing.m)
                .frame(minHeight: theme.controls.bar + theme.spacing.ml)
            }
            Divider().padding(.vertical, theme.spacing.xs)
            HStack(spacing: theme.spacing.s) {
                Button("All") { set(.all) }.buttonStyle(.wash).disabled(selection == .all)
                Button("None") { set(.none) }.buttonStyle(.wash).disabled(selection == .none)
                Spacer()
            }
            .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
            Text(model.mcpChangeIsPending(id) ? "Changes apply the next time Claude starts for this Session."
                                              : "For this Session only. Plugin servers load only when all are on.")
                .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, theme.spacing.m).padding(.bottom, theme.spacing.s)
        }
        .padding(theme.spacing.s)
        .frame(width: 340)
    }

    private func isOn(_ name: String, _ selection: MCPSelection) -> Bool {
        switch selection {
        case .all: true
        case .none: false
        case .only(let names): names.contains(name)
        }
    }

    private func toggle(_ name: String, in selection: MCPSelection, all servers: [MCPServer]) {
        var names: [String] = switch selection {
        case .all: servers.map(\.name)
        case .none: []
        case .only(let n): n
        }
        if let i = names.firstIndex(of: name) { names.remove(at: i) } else { names.append(name) }
        set(names.isEmpty ? .none : Set(names) == Set(servers.map(\.name)) ? .all : .only(names))
    }

    private func set(_ selection: MCPSelection) { Task { await model.setMCPSelection(selection, for: id) } }
}
