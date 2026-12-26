import AppCore
import Runners
import SessionIndex

/// What a harness has that another may not. Known without a process, so the UI can adapt before one runs; what a running
/// one can do is in `StrategyCapabilities` (ADR 0222).
struct HarnessFeatures: OptionSet, Sendable, Hashable {
    let rawValue: Int

    /// `/name` in the composer runs a command; without it, it's text like any other.
    static let slashCommands = Self(rawValue: 1 << 0)
    /// Its TUI can take over a Session, in the embedded terminal.
    static let terminal = Self(rawValue: 1 << 1)
    /// A Session can be followed from the phone or the web (ADR 0064).
    static let remoteControl = Self(rawValue: 1 << 2)
    /// A rewind can undo the agent's file changes too.
    static let restoresFiles = Self(rawValue: 1 << 3)
    /// A mode picked while a turn runs applies to that turn; without it, from the next one.
    static let changesModeDuringTurn = Self(rawValue: 1 << 4)
    /// How long the prompt cache lasts is known, so its timer is shown.
    static let cacheTimer = Self(rawValue: 1 << 5)
    /// Its MCP servers are set up in the app.
    static let mcpSettings = Self(rawValue: 1 << 6)
    /// It's certain when another process runs a Session, so the composer can close for it. Without it that's only
    /// guessed (read-model.md), and sending says it.
    static let knowsOtherProcesses = Self(rawValue: 1 << 7)
    /// It can break down what fills the context.
    static let contextReport = Self(rawValue: 1 << 8)
    /// Its files name the branch it works on. Without it the app notes the branch itself, as pull requests are found by it.
    static let recordsBranch = Self(rawValue: 1 << 9)
}

/// What a Session takes over from the one it's made from.
enum HarnessInheritance {
    /// A fork, or a new Session in place of the first message.
    case fork
    case sideChat
    /// A nested Session, with what was picked for it; nil: the parent's.
    case nested(model: String?, effort: String?, mode: SessionMode?)
}

/// What starting a Session's process takes.
struct HarnessStart {
    var runner: any ChatRunner
    var launch: SessionLaunch
}

/// Everything that differs between harnesses, one implementation each (ADR 0222). No default implementations: a new harness
/// has to answer every question here before it compiles.
@MainActor
protocol HarnessDriver: AnyObject {
    var features: HarnessFeatures { get }

    // New Sessions
    /// A new Session starts with what was picked last (ADR 0156). Once per Session: what's picked in it since stays.
    func begin(_ id: SessionID)
    /// The first prompt is on its way: what the draft held becomes the Session's.
    func commit(_ draft: NewSessionDraft, of id: SessionID)
    func inherit(from parent: SessionID, to id: SessionID, as use: HarnessInheritance)

    // Running (`AppModel.ensureRuntime`)
    /// Throws when it isn't installed, before anything of a draft is settled.
    func checkInstalled(_ services: RunnerServices) throws
    /// The Runner (the Session's last one, if it had one) and how it starts now: new, resumed, forked or rewound.
    func prepareStart(of id: SessionID, services: RunnerServices) throws -> HarnessStart
    /// Listens to what only this harness reports. Before the process starts.
    func connect(_ runtime: SessionRuntime, of id: SessionID)
    /// The process runs.
    func started(_ runtime: SessionRuntime, of id: SessionID) async throws
    func turnEnded(_ id: SessionID, _ result: TurnResult)
    /// Names the running Session in the harness itself.
    func rename(_ id: SessionID, to title: String) async

    // The permission mode
    /// In the menu's order.
    var modes: [SessionMode] { get }
    func summary(of mode: SessionMode) -> String
    /// The summaries take two lines, so the menu is wider.
    var hasLongModeSummaries: Bool { get }
    /// Nil: not known.
    func mode(of id: SessionID) -> SessionMode?
    func pickMode(_ mode: SessionMode, for id: SessionID) async

    // Model and effort
    func modelMenu(_ id: SessionID) -> ModelMenuContent
    /// Reads what the menu needs and doesn't have yet. Starts no process.
    func prepareMenu() async
    /// The model as shown under the field.
    func modelName(of id: SessionID) -> String
    /// The one picked for the Session here, by its ID; nil: none.
    func pickedModel(_ id: SessionID) -> String?
    func pickModel(_ model: String, for id: SessionID) async
    func effort(of id: SessionID) -> EffortChoice?
    func pickEffort(_ effort: EffortChoice, for id: SessionID) async

    // A nested Session's: what the agent asks for (nil: not one it may have), and what its card offers
    func childMode(named name: String) -> SessionMode?
    /// The mode's name as the agent knows it.
    func childName(of mode: SessionMode) -> String
    func childModel(_ asked: String, of parent: SessionID) -> String?
    func childEffort(_ asked: String, of parent: SessionID) -> String?
    var childModels: [ModelChoice] { get }
    /// `model` nil: the Session's own.
    func efforts(ofModel model: String?, for id: SessionID) -> [EffortChoice]
    func displayName(ofModel model: String) -> String
}

/// All a driver sees of the app.
@MainActor
protocol HarnessHost: AnyObject {
    var drafts: [SessionID: NewSessionDraft] { get set }
    var runtimes: [SessionID: SessionRuntime] { get }
    var pendingForks: [SessionID: (from: SessionID, at: String?)] { get }
    var pendingRewinds: [SessionID: AppModel.PendingRewind] { get }
    var selectedSessionID: SessionID? { get }
    var selectedSession: SessionRecord? { get }
    /// The error banner.
    var processStatus: String? { get set }
    /// What the index knows about a Session.
    func record(of id: SessionID) -> SessionRecord?
    func account(of id: SessionID) -> AccountRecord
    /// The tools the app serves to the Session's process.
    func appTools(for id: SessionID) -> AppToolRegistry
}

extension AppModel: HarnessHost {
    func record(of id: SessionID) -> SessionRecord? {
        if let shown = selectedSession, shown.id == id.rawValue { return shown }
        return (try? store.session(id)) ?? nil
    }
}

extension AppModel {
    /// The registry: the one place that goes from a harness to its driver.
    func driver(_ harness: Harness) -> any HarnessDriver {
        switch harness {
        case .claudeCode: claude
        case .codex: codex
        }
    }

    func driver(of id: SessionID) -> any HarnessDriver { driver(harness(of: id)) }

    /// Whether the Session's harness has `feature`. False without a Session.
    func has(_ feature: HarnessFeatures, _ id: SessionID?) -> Bool {
        id.map { driver(of: $0).features.contains(feature) } ?? false
    }
}
