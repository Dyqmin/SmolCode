import AppCore
import Foundation
import Runners

/// What the app last heard from `mcp_status` (ADRs 0129, 0133). Kept per folder and Account, saved to disk.
struct MCPStatusSnapshot: Equatable, Codable {
    var at: Date
    var servers: [MCPServerStatus]
    /// False when only the Account's shared part is known (claude.ai connectors, plugin servers) and not the
    /// folder's own config servers.
    var coversFolder = true
    func status(_ name: String) -> MCPServerStatus? { servers.first { $0.name == name } }
}

/// The statuses on disk (`mcp-status.json` in the app's support folder): names, states and tool lists only,
/// never a server's config.
struct MCPStatusArchive: Codable {
    var folders: [String: MCPStatusSnapshot] = [:]
    var accounts: [String: MCPStatusSnapshot] = [:]
}

/// A sign-in to one server (ADR 0129).
struct MCPSignIn: Equatable {
    enum Phase: Equatable {
        case starting
        /// The browser has the page. `callbackExpected`: the CLI notices the end itself; otherwise (claude.ai)
        /// the user says Done and the app reconnects.
        case waiting(url: URL, callbackExpected: Bool)
        case failed(String)
    }
    var phase: Phase
    /// Tells a stale poll from the current one.
    var token = UUID()
}
