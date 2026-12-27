import AppCore
import Foundation
import Runners
import SessionIndex

/// What a driver tells the app, whichever its harness (ADR 0223). The app decides what it means for the user.
enum HarnessEvent: Sendable {
    /// Lines were added to the Session's file; a new Session's appears with the first ones.
    case transcriptWritten(SessionID)
    /// The agent changed the Session's mode, by the CLI's name for it.
    case modeReported(SessionID, String)
    case contextWindowsLearned([String: Int])
    case planLimitsLearned(SessionID, PlanLimits)
    /// A reply in the Session that no model wrote, such as a local command's.
    case localReply(SessionID, String)
    case loginRequired(SessionID)
    /// How the Session's Account is logged in, as its process says.
    case loginLearned(SessionID, AccountAuthStatus)
    /// Something the user asked for didn't work, in words for them.
    case failed(String)
}

/// All a driver sees of the app: what it can ask, and one way to tell it something. It can change nothing itself.
@MainActor
protocol HarnessContext: AnyObject {
    /// The Session hasn't had its first prompt, so its picks can still change.
    func isDraft(_ id: SessionID) -> Bool
    var runtimes: [SessionID: SessionRuntime] { get }
    var pendingForks: [SessionID: PendingFork] { get }
    var pendingRewinds: [SessionID: AppModel.PendingRewind] { get }
    /// A turn runs in it, here or in another process.
    func isTurnLive(_ id: SessionID) -> Bool
    var selectedSessionID: SessionID? { get }
    var selectedSession: SessionRecord? { get }
    /// What the index knows about a Session.
    func record(of id: SessionID) -> SessionRecord?
    /// The Session has a transcript file already, so it's resumed.
    func transcriptExists(_ id: SessionID) -> Bool
    func account(of id: SessionID) -> AccountRecord
    func account(_ key: AccountKey) -> AccountRecord
    /// The app's own folder for one-off processes that belong to no Session.
    var checksFolder: URL { get }
    /// The tools the app serves to the Session's process.
    func appTools(for id: SessionID) -> AppToolRegistry
    /// What was chosen for the Connectors the Session runs with.
    func connectorChoice(for id: SessionID) -> ConnectorChoice
    /// Claude Code's config file for the Session's Account.
    func claudeJSON(of id: SessionID) -> URL

    func handle(_ event: HarnessEvent)
}

extension AppModel: HarnessContext {
    func isDraft(_ id: SessionID) -> Bool { drafts[id] != nil }
    var checksFolder: URL { paths.support.appending(path: "UsageCheck") }

    func record(of id: SessionID) -> SessionRecord? {
        if let shown = selectedSession, shown.id == id.rawValue { return shown }
        return (try? store.session(id)) ?? nil
    }

    func handle(_ event: HarnessEvent) {
        switch event {
        case .transcriptWritten(let id): transcriptWritten(id)
        case .modeReported(let id, let mode): notePermissionMode(mode, for: id)
        case .contextWindowsLearned(let windows): usage.learn(contextWindows: windows)
        case .planLimitsLearned(let id, let limits): usage.learn(limits, of: driver(of: id).accountKey(of: id))
        case .localReply(let id, let text): usage.received(localReply: text, from: id)
        case .loginRequired(let id): notLoggedIn(id)
        case .loginLearned(let id, let status): loginLearned(status, for: id)
        case .failed(let problem): processStatus = problem
        }
    }
}
