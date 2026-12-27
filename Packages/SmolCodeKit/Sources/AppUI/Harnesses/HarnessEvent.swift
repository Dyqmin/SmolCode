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
    /// Claude Code's config file for an Account.
    func claudeJSON(of account: AccountRecord) -> URL

    func handle(_ event: HarnessEvent)
}

extension AppModel: HarnessContext {
    func isDraft(_ id: SessionID) -> Bool { drafts[id] != nil }
    var checksFolder: URL { paths.support.appending(path: "UsageCheck") }
    func account(of id: SessionID) -> AccountRecord { accounts.account(of: id) }
    func account(_ key: AccountKey) -> AccountRecord { accounts.account(key) }

    /// The CLI's config file for MCP servers: `~/.claude.json` for the Default Account (or beside the launch
    /// override's projects folder), `<folder>/.claude.json` otherwise.
    func claudeJSON(of account: AccountRecord) -> URL { account.isDefault ? paths.claudeJSON : account.config.claudeJSON }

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
        case .loginRequired(let id): accounts.loginRequired(by: id)
        case .loginLearned(let id, let status): accounts.learn(status, from: id)
        case .failed(let problem): processStatus = problem
        }
    }

    func connectorChoice(for id: SessionID) -> ConnectorChoice {
        if let place = connectorPlace(of: id) { return connectors.choice(at: place) }
        // Without a folder there are still the Account's permissions.
        return ConnectorChoice(tools: driver(of: id).connectors.map { connectors.policies(of: $0.storageKey(of: accounts.account(of: id))) } ?? [:])
    }

    // MARK: App tools (ADR 0142)

    /// The Settings switch for the Next step card's `wrap_up` (on unless turned off).
    static let nextStepToolKey = "nextStepTool"

    private var offersNextStep: Bool { defaults.object(forKey: Self.nextStepToolKey) as? Bool ?? true }

    /// The App tools this Session is served from its process's next start, Codex's too (ADR 0215).
    func appTools(for id: SessionID) -> AppToolRegistry {
        .standard(nextStep: offersNextStep,
                  pullRequestStatus: { [weak self] url in await self?.pullRequestReport(id, url: url) ?? "{}" },
                  nestedSessions: nestedTools(for: id))
    }

    /// `get_status`'s answer (ADRs 0178, 0181): the Session's PRs, asked about now; `url` names one of them.
    func pullRequestReport(_ id: SessionID, url: String? = nil) async -> String {
        // The PR may be from the command just before this call: its line is written, but maybe not indexed yet.
        _ = try? await indexer.consume(id)
        if !has(.recordsBranch, id) { noteBranch(of: id) }
        await pullRequests.refreshNow(id)
        let items = pullRequests.bySession[id.rawValue] ?? []
        let problem = items.lazy.compactMap { self.pullRequests.problems[$0.host] }.first
            ?? pullRequests.problems["github.com"]
        return PullRequestReport.text(items, url: url, problem: problem)
    }
}
