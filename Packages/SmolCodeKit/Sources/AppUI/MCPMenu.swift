import AppCore
import Runners
import SwiftUI

/// Per-Session MCP (M2 step 31): a top bar menu choosing which configured servers the Session runs with.
/// "All" adds no flags (plugin servers included); anything else runs with `--strict-mcp-config`.
struct MCPMenu: View {
    @Environment(AppModel.self) private var model
    let id: SessionID

    var body: some View {
        let selection = model.mcpSelection(for: id)
        let servers = model.mcpServers(for: id)
        Menu {
            Button { set(.all) } label: { check(selection == .all, "All Configured Servers") }
            Button { set(.none) } label: { check(selection == .none, "No MCP Servers") }
            if !servers.isEmpty {
                Section("Only These") {
                    ForEach(servers) { server in
                        Button { toggle(server.name, in: selection, all: servers) } label: {
                            check(isOn(server.name, selection), "\(server.name)  (\(server.scope.rawValue))")
                        }
                    }
                }
            }
            Divider()
            Text(model.mcpChangeIsPending(id) ? "Changes apply the next time Claude starts for this Session."
                                              : "Applies to this Session only. Plugin servers load only with “All”.")
        } label: {
            Label("MCP Servers", systemImage: selection == .all ? "puzzlepiece.extension" : "puzzlepiece.extension.fill")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.button).buttonStyle(.chrome).menuIndicator(.hidden)
        .help(help(selection))
    }

    private func check(_ on: Bool, _ title: String) -> some View {
        on ? Label(title, systemImage: "checkmark") : Label(title, systemImage: "")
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
        set(names.isEmpty ? .none : .only(names))
    }

    private func set(_ selection: MCPSelection) { Task { await model.setMCPSelection(selection, for: id) } }

    private func help(_ selection: MCPSelection) -> String {
        switch selection {
        case .all: "MCP servers: all configured (the CLI's default)"
        case .none: "MCP servers: none for this Session"
        case .only(let n): "MCP servers for this Session: " + n.joined(separator: ", ")
        }
    }
}
