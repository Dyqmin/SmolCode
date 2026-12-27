import AppCore
import Foundation
import Runners
import SessionIndex

/// What the user chose for the Connectors of a Session's folder and Account. The app keeps it; the harness's part applies it at each start.
struct ConnectorChoice {
    var selection: MCPSelection = .all
    /// Tools with a permission of their own, by server.
    var tools: [String: [String: MCPToolPolicy]] = [:]
    /// The servers as they were last seen.
    var known: [MCPServerStatus] = []
}

/// What differs in how a harness's Connectors are shown, known without a process.
struct ConnectorTraits {
    /// Asking a Session's running process for the status starts nothing, so the app may do it unasked.
    var readingIsFree: Bool
    /// Signing in takes a process of its own, also while the Session's runs.
    var signsInWithHelper: Bool
    /// The saved statuses follow an added or removed server, and an added one is asked about right away.
    var listsChangesAtOnce: Bool
    /// Where a server can be added, the first one picked at first.
    var addScopes: [MCPServer.Scope]
    /// Which servers can be removed here.
    var removeScopes: [MCPServer.Scope]
    var transports: [MCPServerDraft.Transport]
    /// The file of a repo's own servers.
    var projectFile: String
    /// The tool permission that leaves the decision to the harness.
    var defaultPolicy: (title: String, symbol: String)
    var policyNote: String
    /// What's known before the first status.
    var beforeStatus: String
    /// Why a server from the config may be missing in a status.
    var notLoaded: String
    /// The sheet's first lines, for a folder.
    var intro: (String) -> String
}

/// Whose Connectors: a Session's folder and Account, with its harness's part. Taken when work starts, so what comes back later is kept where it
/// was asked for: a new Session's folder, agent and Account can change meanwhile.
@MainActor
struct ConnectorPlace {
    let session: SessionID
    let folder: URL
    let account: AccountRecord
    let connectors: any HarnessConnectors
    /// What the Account's choices and statuses are kept under.
    var accountKey: String { connectors.storageKey(of: account) }
    /// What the folder's are.
    var key: String { accountKey + ":" + folder.standardizedFileURL.path }
}

/// How a sign-in ended that the browser was opened for.
enum ConnectorSignInEnd { case signedIn, failed(String) }

/// A process that can be asked about a folder's servers: a Session's own, or a helper started for a click (ADR 0135).
@MainActor
protocol ConnectorControl: AnyObject {
    func status() async throws -> [MCPServerStatus]
    /// Once the servers have started, or failed to.
    func settledStatus() async throws -> [MCPServerStatus]
    /// Starts a sign-in; the page is for the user's browser.
    func signIn(_ server: String) async throws -> MCPAuthStart
    /// Waits for the browser to come back, while it's still `wanted`. `report`: a status learned on the way.
    func followSignIn(_ server: String, wanted: () -> Bool, report: ([MCPServerStatus]) -> Void) async -> ConnectorSignInEnd
    func reconnect(_ server: String) async throws
    /// A Session's process that can't tell any more until it restarts, by the error it answered with.
    func needsRestart(after error: any Error) -> Bool
    /// Ends a helper. A Session's own process stays.
    func stop() async
}

/// A harness's Connectors (MCP servers): the optional part of its driver (ADR 0229). The app keeps the choices, the statuses and the
/// sign-ins, the same for every harness; this is how the harness reads, applies and changes them.
@MainActor
protocol HarnessConnectors: AnyObject {
    var traits: ConnectorTraits { get }
    /// Under what the app keeps the Account's choices and statuses. Without a `|`.
    func storageKey(of account: AccountRecord) -> String
    /// The servers in the config, as far as they're known without a process.
    func servers(at place: ConnectorPlace) -> [MCPServer]
    /// The Session's own process, if it runs.
    func running(_ id: SessionID) -> (any ConnectorControl)?
    /// Nil: the harness isn't installed.
    func startHelper(at place: ConnectorPlace, services: RunnerServices) async throws -> (any ConnectorControl)?
    /// A status as it's kept, when a process that runs with the choice leaves out what's switched off or blocked.
    func complete(_ status: [MCPServerStatus], from last: [MCPServerStatus], choice: ConnectorChoice) -> [MCPServerStatus]
    /// Adds, removes or signs out: the harness writes its own config. `known`: the servers as they were last seen. Throws with its own words.
    func change(_ change: MCPConfigCommand, at place: ConnectorPlace, known: [MCPServerStatus], services: RunnerServices) async throws
    /// The config or a sign-in changed: tells the Account's running Sessions. Returns the ones that need a restart for it.
    func serversChanged(for account: AccountRecord) async -> [SessionID]
    /// Why a sign-in couldn't start, in words for the user.
    func signInFailure(_ error: any Error) -> String
}
