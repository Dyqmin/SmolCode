import AppCore
import CommandSystem
import Foundation
import ReadModel
import Runners
import SessionIndex

/// How a harness differs from another where nothing has to be done for it; what it does something for is a part of its driver
/// (`HarnessParts`, ADR 0232). Known without a process, so the UI can adapt before one runs; what a running
/// one can do is in `StrategyCapabilities` (ADR 0222).
struct HarnessFeatures: OptionSet, Sendable, Hashable {
    let rawValue: Int

    /// A mode picked while a turn runs applies to that turn; without it, from the next one.
    static let changesModeDuringTurn = Self(rawValue: 1 << 4)
    /// How long the prompt cache lasts is known, so its timer is shown.
    static let cacheTimer = Self(rawValue: 1 << 5)
    /// It's certain when another process runs a Session, so the composer can close for it. Without it that's only
    /// guessed (read-model.md), and sending says it.
    static let knowsOtherProcesses = Self(rawValue: 1 << 7)
    /// Its files name the branch it works on. Without it the app notes the branch itself, as pull requests are found by it.
    static let recordsBranch = Self(rawValue: 1 << 9)
    /// Any message of yours can be rewound to or edited. Without it, one that can't be is refused before its editor opens.
    static let rewindsToAnyMessage = Self(rawValue: 1 << 10)
    /// A tool call is in its file as soon as it's made; without it, only once it's answered.
    static let writesCallsAtOnce = Self(rawValue: 1 << 11)
    /// A Session's transcript can go on in another file while it's open.
    static let movesTranscripts = Self(rawValue: 1 << 12)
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

/// Where a fork is cut from its parent.
struct ForkPoint: Equatable {
    /// The last line it keeps, which the preview shows up to. Nil: everything.
    var lastLine: String?
    /// The harness's own ID of the turn it keeps last, for one that forks between turns.
    var turn: String?
}

/// A Session that starts as a fork, before its first prompt (ADR 0039).
struct PendingFork {
    var from: SessionID
    var point = ForkPoint()
}

/// Why the harness can't do what was asked, as a sentence for the user.
struct HarnessRefusal: Error { var reason: String }

/// What a start found out, for the app to act on before the first prompt goes out.
struct HarnessStarted {
    /// The harness's own ID for the Session, when it's new.
    var thread: String?
    /// The file the transcript goes on in: a new Session's, or the one a rewind made. Nil: where it was.
    var file: URL?
}

extension URL {
    /// Whether it's in `folder`, at any depth. The file watcher names files by their real path, which a folder's may not be.
    func isInside(_ folder: URL) -> Bool {
        func holds(_ file: URL, _ folder: URL) -> Bool { file.path.hasPrefix(folder.path.hasSuffix("/") ? folder.path : folder.path + "/") }
        return holds(standardizedFileURL, folder.standardizedFileURL) || holds(resolvingSymlinksInPath(), folder.resolvingSymlinksInPath())
    }
}

/// Everything that differs between harnesses, one implementation each (ADR 0222). No default implementations: a new harness
/// has to answer every question here before it compiles.
@MainActor
protocol HarnessDriver: AnyObject {
    var context: (any HarnessContext)! { get }
    var features: HarnessFeatures { get }
    /// It's set up on this Mac, so new Sessions can use it.
    var isAvailable: Bool { get }
    /// Its MCP servers, set up in the app; nil: not here (ADR 0229).
    var connectors: (any HarnessConnectors)? { get }
    // The other parts it may have; nil: not here (ADR 0232)
    var contextReport: (any HarnessContextReport)? { get }
    var remoteControl: (any HarnessRemoteControl)? { get }
    var terminal: (any HarnessTerminal)? { get }
    var fileRestore: (any HarnessFileRestore)? { get }
    var planMode: (any HarnessPlanMode)? { get }

    // Its Accounts (ADRs 0109, 0228): each a folder of the harness's, with a login and Sessions of its own
    /// Its own among these, the default one first. True: the folders it reads are others now.
    func setAccounts(_ accounts: [AccountRecord]) -> Bool
    /// The one whose folder holds the file.
    func account(owning file: URL) -> AccountRecord?
    /// What a process needs to run under it.
    func environment(of account: AccountRecord) -> [String: String]
    var accountTexts: HarnessAccountTexts { get }
    /// Why this folder can't be a new Account's, as a sentence; nil: it can.
    func problem(withAccountFolder path: String) -> String?
    /// The variables among these that win over every Account's own login.
    func overridingCredentials(in environment: [String: String]) -> [String]
    /// Asks the harness, because the user did.
    func loginStatus(of account: AccountRecord, services: RunnerServices) async throws -> AccountAuthStatus
    /// Begins a login that the user finishes.
    func logIn(to account: AccountRecord, services: RunnerServices) async throws -> AccountLogin

    // Its files
    /// Every Account's transcripts, the default one's first, for the index.
    var sources: [any TranscriptSource] { get }
    /// The file is in this harness's own folders, whatever it is. Never by its name: two harnesses may name theirs alike.
    func owns(_ file: URL) -> Bool
    /// The Session whose transcript one of its files is; nil: not a transcript.
    func sessionID(ofFile file: URL) -> SessionID?
    /// An indexed Session is about to be shown, or its row changed while it was.
    func note(_ record: SessionRecord)
    /// The file a Session's transcript is in; nil: none is known yet. `record`: its row in the index, if it has one.
    func transcriptFile(of id: SessionID, record: SessionRecord?) -> URL?
    /// Where the lines of a file's own begin, when it goes on from another file; else 0.
    func ownLinesStart(in file: URL) -> ByteOffset
    /// Its files don't say when a turn ends, so a Session someone writes to counts as working for a while. False: `startWatching`
    /// reports the working ones.
    var writesMeanWork: Bool { get }
    /// Calls `changed` with the transcripts that changed, and `working` with every Session working now, wherever it runs, when that
    /// changes (never, if writes mean work). Again: in place of the last call. Spawns nothing.
    func startWatching(_ changed: @escaping ProjectsWatcher.Handler, working: @escaping @MainActor (Set<SessionID>) -> Void)

    // Its commands
    /// What `/` offers in this Session.
    func commands(of id: SessionID) -> CommandRegistry
    /// Reads the ones in files, for the Workspace's repos and Account, and follows their changes. Starts no process.
    func readCommands(repos: [URL], account: AccountRecord)

    // New Sessions
    /// A new Session starts with what was picked last (ADR 0156). Once per Session: what's picked in it since stays.
    func begin(_ id: SessionID)
    /// The first prompt is on its way: what the draft held becomes the Session's.
    func commit(_ id: SessionID)
    func inherit(from parent: SessionID, to id: SessionID, as use: HarnessInheritance)

    // Forks and rewinds. What can't be done throws a `HarnessRefusal`.
    /// Where a fork that keeps `message` (a line's ID) is cut; nil: one that keeps everything. Fixed when the fork is made: the preview
    /// shows what it will have, whatever the parent does until then.
    func forkPoint(of parent: SessionID, at message: String?, in file: URL?) async throws -> ForkPoint
    /// The same for a task that moved with a tool call: what the parent talked about since isn't the task's. Nil: not found.
    func forkPoint(atCall call: String, in file: URL) async -> ForkPoint?
    /// The Session has something to rewind.
    func canRewind(_ id: SessionID) -> Bool
    /// What a rewind to before the prompt in row `index` launches with (`SessionLaunch.rewind`).
    func rewindPoint(before index: Int, in transcript: TranscriptModel) async throws -> String

    // Running (`RuntimeCoordinator.start`)
    /// Reads the plan's limits because the user asked: free, and saves no Session. Throws a `HarnessRefusal` when the answer has none.
    func readPlanLimits(_ key: AccountKey, services: RunnerServices) async throws -> PlanLimits
    /// Throws when it isn't installed, before anything of a draft is settled.
    func checkInstalled(_ services: RunnerServices) throws
    /// The Runner (the Session's last one, if it had one) and how it starts now: new, resumed, forked or rewound.
    func prepareStart(of id: SessionID, services: RunnerServices) throws -> HarnessStart
    /// Listens to what only this harness reports. Before the process starts.
    func connect(_ runtime: SessionRuntime, of id: SessionID)
    /// The process runs. Keeps nothing of what it returns: the start can still fail.
    func started(_ runtime: SessionRuntime, of id: SessionID) async -> HarnessStarted
    /// The index has it too, so it's the Session's from now on.
    func remember(_ started: HarnessStarted, of id: SessionID)
    func turnEnded(_ id: SessionID, _ result: TurnResult)
    /// The Runner says the goal is met: whether the transcript agrees (ADR 0226). Asked once its lines are written.
    func goalWasMet(in transcript: URL?) async -> Bool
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
    func prepareMenu(of id: SessionID?) async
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
    func childModels(of parent: SessionID) -> [ModelChoice]
    /// `model` nil: the Session's own.
    func efforts(ofModel model: String?, for id: SessionID) -> [EffortChoice]
    func displayName(ofModel model: String) -> String
}

extension HarnessDriver {
    /// The login the Session runs under. What the app keeps per Account is kept under it, so harnesses never mix.
    func accountKey(of id: SessionID) -> AccountKey { context.account(of: id).key }
}

/// What the Account form says about a harness's folder.
struct HarnessAccountTexts {
    /// "~/.claude": the Default Account's.
    var defaultFolder: String
    /// An example for a new one.
    var example: String
    var folderHelp: String
    /// How to get rid of a login, which removing an Account leaves in place.
    var logOut: String
}

/// A login the harness has begun.
enum AccountLogin {
    /// In a script for Terminal. The app can't see how it ends.
    case terminal(script: URL)
    /// On this page. `ended`: nil when it worked, else why it didn't.
    case browser(URL, ended: @MainActor () async -> String?, cancel: @MainActor () async -> Void)
}
