import AppCore
import CommandSystem
import Foundation
import Processes
import ReadModel
import Runners
import SessionIndex

/// What the app knows about a Codex Session it opened or started, beside its row in the index (ADR 0213).
struct CodexSession {
    /// The rollout file; nil before the first prompt of a new Session.
    var file: URL?
    /// Codex's ID for it; nil until Codex has picked one.
    var threadID: String?
}

/// What was picked for a Codex Session (ADR 0214).
struct CodexPicks: Codable, Equatable {
    var mode: SessionMode?
    var model: String?
    var effort: String?
    /// Plan mode is on. Not a mode of its own here: `mode` is how the plan will be carried out. Never handed to another Session but a nested one's
    /// (`inherit`), and never the last pick.
    var plans: Bool?
    /// The plan the user rejected last. Codex isn't told, so its file still ends with it.
    var rejectedPlan: String?
}

/// Codex's side of what differs between harnesses (ADR 0222): the same controls as Claude's with Codex's own values, sent with
/// every turn, so a pick applies from the next one (ADR 0214).
@MainActor @Observable
final class CodexDriver: HarnessDriver, HarnessPlanMode {
    let features: HarnessFeatures = [.movesTranscripts]

    /// It has run on this Mac: it made its folder.
    var isAvailable: Bool { homes.contains { FileManager.default.fileExists(atPath: $0.path) } }

    @ObservationIgnored unowned var context: (any HarnessContext)!
    @ObservationIgnored private lazy var mcp = CodexConnectors(driver: self)
    var connectors: (any HarnessConnectors)? { mcp }
    /// Nothing in its protocol breaks the context down (codex-facts).
    var contextReport: (any HarnessContextReport)? { nil }
    var remoteControl: (any HarnessRemoteControl)? { nil }
    var fileRestore: (any HarnessFileRestore)? { nil }
    var planMode: (any HarnessPlanMode)? { self }
    var terminal: (any HarnessTerminal)? { nil }
    /// Tests run Sessions on an in-memory process instead of the CLI.
    @ObservationIgnored var launcher: (any CodexLaunching)?
    @ObservationIgnored private let defaults: UserDefaults
    /// The Default Account's folder; nil when the app has none.
    @ObservationIgnored private let defaultHome: URL?
    @ObservationIgnored private var accounts = [AccountRecord.default(.codex)]
    /// Every Account's folder, the default one first.
    @ObservationIgnored private(set) var homes: [URL]
    @ObservationIgnored private var watchers: [CodexWatcher] = []
    @ObservationIgnored private var changed: ProjectsWatcher.Handler?
    @ObservationIgnored private var reportWorking: (@MainActor (Set<SessionID>) -> Void)?
    /// The working threads in each Account's folder.
    @ObservationIgnored private var working: [URL: Set<String>] = [:]

    /// The Sessions opened or started since launch, and the ones started here by Codex's ID for them.
    var sessions: [SessionID: CodexSession] = [:]
    @ObservationIgnored var threads: [String: SessionID]

    /// Mode, model and effort picked for Codex Sessions, kept across restarts.
    private var picks: [SessionID: CodexPicks] = [:] {
        didSet {
            guard picks != oldValue else { return }
            let all = Dictionary(uniqueKeysWithValues: picks.map { ($0.key.rawValue, $0.value) })
            defaults.set(try? JSONEncoder().encode(all), forKey: "codexPicks")
        }
    }
    /// The commands as files have them, and as a running Session's Codex lists them: that one knows plugins and what's turned off.
    @ObservationIgnored private let registry = CodexDriver.registry()
    private var listed: [SessionID: CommandRegistry] = [:]
    @ObservationIgnored private let commandFiles = CommandFiles()
    /// Codex's models, as it last listed them, by Account: plans differ, and each folder has a config of its own.
    private(set) var catalogs: [AccountKey: CodexCatalog] = [:]

    init(defaults: UserDefaults, home: URL?, threads: [String: SessionID]) {
        (self.defaults, defaultHome, homes, self.threads) = (defaults, home, home.map { [$0] } ?? [], threads)
        let all = defaults.data(forKey: "codexPicks").flatMap { try? JSONDecoder().decode([String: CodexPicks].self, from: $0) } ?? [:]
        picks = Dictionary(uniqueKeysWithValues: all.map { (SessionID($0.key), $0.value) })
        func read(_ data: Data?) -> CodexCatalog? { data.flatMap { try? JSONDecoder().decode(CodexCatalog.self, from: $0) } }
        for (text, data) in defaults.dictionary(forKey: "codexCatalogs") ?? [:] { AccountKey(text: text).map { catalogs[$0] = read(data as? Data) } }
        // Before Codex had Accounts there was one.
        if catalogs.isEmpty { catalogs[AccountKey(.codex)] = read(defaults.data(forKey: "codexCatalog")) }
    }

    // MARK: Its commands

    private static func registry() -> CommandRegistry {
        let registry = CommandRegistry()
        registry.setEntries(CodexCommands.builtIns, for: .builtIns)
        return registry
    }

    func commands(of id: SessionID) -> CommandRegistry {
        guard let own = listed[id], context.runtimes[id]?.runner.isProcessRunning == true else { return registry }
        return own
    }

    func readCommands(repos: [URL], account: AccountRecord) {
        guard let home = home(of: account) else { return }
        commandFiles.read(CodexSkillRoots(home: home, repos: repos, user: defaultHome?.deletingLastPathComponent())) { [weak self] in self?.registry.setEntries($0, for: .discovered) }
    }

    private func readSkills(of id: SessionID, _ runner: CodexRunner, in folder: URL) async {
        guard let skills = try? await runner.skills(in: folder) else { return }
        let own = listed[id] ?? Self.registry()
        own.setEntries(CommandResolution.resolve(skills.map { skill in
            let scope: CommandScope? = switch skill.scope { case .repo: .project; case .user: .user; case .system, .admin, nil: nil }
            return CodexCommands.skill(name: skill.name, summary: skill.summary, scope: scope, source: skill.isPlugins ? .plugin : .skill, file: skill.file)
        }), for: .discovered)
        listed[id] = own
    }

    // MARK: New Sessions

    func begin(_ id: SessionID) { if picks[id] == nil { picks[id] = lastPicks } }

    func commit(_ id: SessionID) {}

    func inherit(from parent: SessionID, to id: SessionID, as use: HarnessInheritance) {
        let settings = turnSettings(parent)
        picks[id] = switch use {
        // The mode is the last one picked, so never the parent's Bypass (ADR 0175).
        case .fork: CodexPicks(mode: lastPicks.mode, model: settings.model, effort: settings.effort)
        case .sideChat: CodexPicks(mode: currentMode(parent), model: settings.model, effort: settings.effort)
        case .nested(let model, let effort, let mode):
            // One a planning Session starts plans too: it may be no looser than its parent (ADR 0205).
            CodexPicks(mode: mode.flatMap { $0 == .plan ? nil : $0 } ?? currentMode(parent), model: model ?? modelToSend(parent),
                       effort: effort ?? self.effort(of: parent)?.id, plans: (mode ?? self.mode(of: parent)) == .plan ? true : nil)
        }
    }

    // MARK: Its Accounts (ADR 0228)

    func setAccounts(_ accounts: [AccountRecord]) -> Bool {
        let all = accounts.isEmpty ? [.default(.codex)] : accounts
        self.accounts = all.filter(\.isDefault) + all.filter { !$0.isDefault }
        let folders = self.accounts.compactMap(home(of:))
        guard folders != homes else { return false }
        homes = folders
        watch()
        return true
    }

    func home(of account: AccountRecord) -> URL? { account.configDir.map { URL(fileURLWithPath: $0) } ?? defaultHome }

    func account(owning file: URL) -> AccountRecord? { accounts.first { home(of: $0).map { file.isInside($0) } ?? false } }

    func environment(of account: AccountRecord) -> [String: String] { home(of: account).map { ["CODEX_HOME": $0.path] } ?? [:] }

    let accountTexts = HarnessAccountTexts(
        defaultFolder: "~/.codex", example: "~/.codex-work",
        folderHelp: "Codex's folder (CODEX_HOME) for this login. It must exist; Choose… can make it. A new one starts with its own settings, MCP servers and Sessions. Skills in ~/.agents/skills are there in every Account.",
        logOut: "CODEX_HOME=<folder> codex logout")

    /// Codex doesn't start with a folder that isn't there.
    func problem(withAccountFolder path: String) -> String? {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
            return "This folder doesn't exist. Make it with Choose…, or in Finder."
        }
        // Codex knows a folder by where it really is, so another spelling isn't another login.
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return homes.contains { $0.resolvingSymlinksInPath().path == real } ? "Another Account already uses this folder." : nil
    }

    func overridingCredentials(in environment: [String: String]) -> [String] { ["CODEX_ACCESS_TOKEN"].filter { environment[$0]?.isEmpty == false } }

    func loginStatus(of account: AccountRecord, services: RunnerServices) async throws -> AccountAuthStatus {
        let helper = try await CodexHelper.start(launcher(services, home: home(of: account)), cwd: context.checksFolder)
        do {
            let status = try await helper.loginStatus()
            await helper.stop()
            return status
        } catch {
            await helper.stop()
            throw error
        }
    }

    /// Codex's own sign-in page; it listens for the answer itself, so its process runs until then.
    func logIn(to account: AccountRecord, services: RunnerServices) async throws -> AccountLogin {
        let helper = try await CodexHelper.start(launcher(services, home: home(of: account)), cwd: context.checksFolder)
        do {
            let login = try await helper.logIn()
            return .browser(login.page, ended: {
                let problem = await login.ended()
                await helper.stop()
                return problem
            }, cancel: { await login.cancel() })
        } catch {
            await helper.stop()
            throw error
        }
    }

    // MARK: Its files and threads

    var sources: [any TranscriptSource] { homes.map(CodexHome.init) }
    func owns(_ file: URL) -> Bool { homes.contains { file.isInside($0) } }
    func sessionID(ofFile file: URL) -> SessionID? { CodexRollout.threadID(of: file).map { threads[$0] ?? SessionID($0) } }

    var writesMeanWork: Bool { false }

    func startWatching(_ changed: @escaping ProjectsWatcher.Handler, working: @escaping @MainActor (Set<SessionID>) -> Void) {
        self.changed = changed
        reportWorking = working
        watch()
    }

    private func watch() {
        guard let changed else { return }
        // A folder still there keeps its threads until its new watcher reports.
        working = working.filter { homes.contains($0.key) }
        watchers = homes.map { home in
            CodexWatcher(home: home, holders: ProcessTable.holders, working: { [weak self] threads in
                // In the order they came, which tasks don't promise.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.noteWorking(threads, in: home) } }
            }, handler: changed)
        }
        for watcher in watchers { watcher.start() }
        reportSessions()
    }

    private func noteWorking(_ threads: Set<String>, in home: URL) {
        guard homes.contains(home) else { return }
        working[home] = threads
        reportSessions()
    }

    private func reportSessions() { reportWorking?(Set(working.values.joined().map { threads[$0] ?? SessionID($0) })) }

    /// An indexed Session is about to be shown or started.
    func note(_ record: SessionRecord) {
        guard record.harness == .codex else { return }
        let file = file(of: record)
        sessions[record.sessionID, default: CodexSession()].file = file
        sessions[record.sessionID]?.threadID = record.threadId
    }

    /// An indexed Session's file. After a rewind here the index names the old one for a moment: a thread's latest file has the
    /// highest ID.
    func file(of record: SessionRecord) -> URL {
        guard let known = sessions[record.sessionID]?.file, CodexRollout.fileID(of: known) > CodexRollout.fileID(of: record.url),
              FileManager.default.fileExists(atPath: known.path) else { return record.url }
        return known
    }

    func transcriptFile(of id: SessionID, record: SessionRecord?) -> URL? { record.map(file(of:)) ?? sessions[id]?.file }
    func ownLinesStart(in file: URL) -> ByteOffset { CodexRollout.inheritedLength(of: file) }

    // MARK: Forks and rewinds, by whole turns

    private func turns(in file: URL) async -> CodexTurns {
        await Task.detached(priority: .userInitiated) { try? TranscriptFileReader(fileURL: file).codexTurns() }.value ?? CodexTurns()
    }

    /// Codex forks between turns, so a fork keeps the whole turn `message` is in; without one, everything up to the last turn that
    /// is over (ADR 0218).
    func forkPoint(of parent: SessionID, at message: String?, in file: URL?) async throws -> ForkPoint {
        guard let file else { throw HarnessRefusal(reason: "Couldn't fork: the Session's transcript is unknown.") }
        let turns = await turns(in: file)
        // A turn without an end is only running if the Session is: its process may have died in it.
        let running = context.isTurnLive(parent) ? turns.turns.last.flatMap { $0.hasEnded ? nil : $0.id } : nil
        guard let message else {
            guard let last = turns.turns.last(where: { $0.id != running }) else {
                throw HarnessRefusal(reason: "Couldn't fork: no turn has finished yet.")
            }
            return ForkPoint(lastLine: last.lastLine, turn: last.id)
        }
        guard let (turn, isSplit) = turns.turn(ofLine: message) else {
            throw HarnessRefusal(reason: "Couldn't fork: the message's turn is unknown.")
        }
        guard turn.id != running else { throw HarnessRefusal(reason: "Couldn't fork from here: wait for the turn to finish.") }
        guard !isSplit else {
            throw HarnessRefusal(reason: "Couldn't fork from here: Codex forks between turns, and you wrote again during this one.")
        }
        return ForkPoint(lastLine: turn.lastLine, turn: turn.id)
    }

    /// The turn that moved the task. While it runs, Codex takes the conversation as it is (ADR 0219).
    func forkPoint(atCall call: String, in file: URL) async -> ForkPoint? {
        guard let turn = await turns(in: file).turn(ofLine: call)?.turn, turn.hasEnded else { return nil }
        return ForkPoint(lastLine: turn.lastLine, turn: turn.id)
    }

    func canRewind(_ id: SessionID) -> Bool { sessions[id]?.file != nil }

    /// The turn it takes away first (ADR 0221). Codex can't cut a turn in two, so a message sent while one ran is refused.
    func rewindPoint(before index: Int, in transcript: TranscriptModel) async throws -> String {
        guard case .prompt(let message?, _) = transcript.rows[index] else {
            throw HarnessRefusal(reason: "Couldn't rewind: the message's turn is unknown.")
        }
        let turns = await turns(in: transcript.fileURL)
        if let turn = turns.turn(begunBy: message) {
            guard !turn.isReview else {
                throw HarnessRefusal(reason: "Couldn't rewind to here: Codex can't go back to before a review. Rewind to an earlier message, or fork.")
            }
            return turn.id
        }
        throw HarnessRefusal(reason: turns.turn(ofLine: message) == nil
            ? "Couldn't rewind: the message's turn is unknown."
            : "Couldn't rewind to here: Codex rewinds whole turns, and you sent this message during one. Rewind to the message that started it.")
    }

    // MARK: Running

    func checkInstalled(_ services: RunnerServices) throws { _ = try launcher(services, home: defaultHome) }

    /// Asks a process that runs under the same login, else a helper.
    func readPlanLimits(_ key: AccountKey, services: RunnerServices) async throws -> PlanLimits {
        let running = context.runtimes.lazy.filter { self.accountKey(of: $0.key) == key }.compactMap { $0.value.runner as? CodexRunner }.first(where: \.isProcessRunning)
        let limits = if let running { try await running.planLimits() } else {
            PlanLimits(codexRead: try await CodexHelper.ask(launcher(services, home: home(of: context.account(key))), PlanLimits.codexRequest.method, PlanLimits.codexRequest.params, cwd: context.checksFolder))
        }
        guard let limits else { throw HarnessRefusal(reason: "Codex reports no limits for this login") }
        return limits
    }

    /// Its folder, for whatever is asked or started for the Session.
    func home(of id: SessionID) -> URL? { home(of: context.account(of: id)) }

    /// Starts Codex with `home` as its folder.
    func launcher(_ services: RunnerServices, home: URL?) throws -> any CodexLaunching {
        if let launcher { return launcher }
        guard let executable = CLIExecutable.locate("codex", environment: services.environment.values) else {
            throw CodexError(method: "PATH", message: "`codex` isn't installed or isn't on the PATH")
        }
        return SupervisedCodexLauncher(supervisor: services.supervisor, executable: executable, environment: services.environment.values, home: home)
    }

    func prepareStart(of id: SessionID, services: RunnerServices) throws -> HarnessStart {
        // Not opened since the app started: only the index knows its thread.
        if sessions[id] == nil, let record = context.record(of: id) { note(record) }
        let runner = try context.runtimes[id]?.runner as? CodexRunner
            ?? CodexRunner(launcher: launcher(services, home: home(of: id)), lock: services.locks, threadID: sessions[id]?.threadID)
        // The one it had was never said anything in, so it can't be resumed (codex-facts): the Runner has let go of it.
        if runner.threadID == nil { sessions[id]?.threadID = nil }
        runner.turnSettings = { [weak self] in self?.turnSettings(id) ?? CodexTurnSettings() }
        runner.appTools = { [weak context] in context?.appTools(for: id) ?? AppToolRegistry(servers: []) }
        runner.connectorRules = { [weak context] in context.map { CodexConnectors.rules($0.connectorChoice(for: id)) } ?? CodexConnectorRules() }
        runner.skillFile = { [weak self] name in self?.commands(of: id).entries.first { $0.invocation == "$" + name }?.fileURL }
        return HarnessStart(runner: runner, launch: try launch(id))
    }

    private func launch(_ id: SessionID) throws -> SessionLaunch {
        if sessions[id]?.threadID != nil { return context.pendingRewinds[id].map { .rewind(id, at: $0.anchor) } ?? .resume(id) }
        guard let fork = context.pendingForks[id] else { return .new(id) }
        guard let thread = sessions[fork.from]?.threadID ?? context.record(of: fork.from)?.threadId else {
            throw CodexError(method: "thread/fork", message: "the Session it's a fork of is unknown")
        }
        return .fork(id, from: SessionID(thread), at: fork.point.turn)  // no turn: as far as the conversation is, in the middle of one too
    }

    func connect(_ runtime: SessionRuntime, of id: SessionID) {
        runtime.onPlanLimits = { [weak context] in context?.handle(.planLimitsLearned(id, $0)) }
        runtime.onNotLoggedIn = { [weak context] in context?.handle(.loginRequired(id)) }
        runtime.onTranscriptWritten = { [weak context] in context?.handle(.transcriptWritten(id)) }
    }

    func started(_ runtime: SessionRuntime, of id: SessionID) async -> HarnessStarted {
        guard let runner = runtime.runner as? CodexRunner else { return HarnessStarted() }
        var started = HarnessStarted(file: runner.transcript)
        if let thread = runner.threadID, thread != sessions[id]?.threadID { started.thread = thread }
        let folder = runtime.cwd
        runner.skillsChanged = { [weak self, weak runner] in
            guard let runner else { return }
            Task { await self?.readSkills(of: id, runner, in: folder) }
        }
        Task { [weak self] in await self?.readSkills(of: id, runner, in: folder) }
        Task { [weak self] in
            guard let catalog = try? await runner.catalog() else { return }
            self?.store(catalog, of: self?.accountKey(of: id))
        }
        Task { [weak context] in
            if let status = try? await runner.loginStatus() { context?.handle(.loginLearned(id, status)) }
        }
        // Its updates come with model calls only, and may leave things out: this is what they add to.
        Task { [weak context] in
            if let limits = try? await runner.planLimits() { context?.handle(.planLimitsLearned(id, limits)) }
        }
        return started
    }

    func remember(_ started: HarnessStarted, of id: SessionID) {
        if let thread = started.thread {
            threads = threads.filter { $0.value != id }  // one it never said anything in
            threads[thread] = id
            sessions[id, default: CodexSession()].threadID = thread
        }
        if let file = started.file { sessions[id, default: CodexSession()].file = file }
    }

    func turnEnded(_ id: SessionID, _ result: TurnResult) {}
    /// Its own word is all there is: the file doesn't have it.
    func goalWasMet(in transcript: URL?) async -> Bool { true }

    func rename(_ id: SessionID, to title: String) async { try? await (context.runtimes[id]?.runner as? CodexRunner)?.rename(title) }

    // MARK: What an agent may pick for a child

    func childMode(named name: String) -> SessionMode? { SessionMode(rawValue: name) }
    func childName(of mode: SessionMode) -> String { mode.rawValue }
    /// Codex isn't offered a model for a child (ADR 0216).
    func childModel(_ asked: String, of parent: SessionID) -> String? { nil }

    /// One its model takes, at or below the Session's own.
    func childEffort(_ asked: String, of parent: SessionID) -> String? {
        let offered = catalog(of: parent)?.model(model(of: parent))?.efforts.map(\.id) ?? []
        guard let own = effort(of: parent).flatMap({ offered.firstIndex(of: $0.id) }), let index = offered.firstIndex(of: asked) else { return nil }
        return index <= own ? asked : nil
    }

    func childModels(of parent: SessionID) -> [ModelChoice] { (catalog(of: parent)?.models ?? []).map { ModelChoice(id: $0.id, name: $0.name, isCurrent: false) } }

    func efforts(ofModel model: String?, for id: SessionID) -> [EffortChoice] {
        (catalog(of: id)?.model(model ?? self.model(of: id))?.efforts ?? []).map(EffortChoice.init(codex:))
    }

    func displayName(ofModel model: String) -> String { model }

    // MARK: Mode

    /// Its Runner says what each one means.
    let modes: [SessionMode] = [.manual, .auto, .plan, .bypass]
    let hasLongModeSummaries = true

    /// Codex edits inside the folder without asking, also in Manual, unlike Claude: the line must say so (ADR 0213).
    func summary(of mode: SessionMode) -> String {
        switch mode {
        case .auto: "Edits files here and in temp folders without asking; Codex’s own reviewer decides on the rest"
        case .bypass: "Never asks, and has no sandbox — use with care"
        case .plan: "Reads and proposes a plan first; asks before anything that writes"
        case .manual, .acceptEdits: "Edits files here and in temp folders without asking; asks you about the rest"
        }
    }

    func mode(of id: SessionID) -> SessionMode? { isPlanMode(id) ? .plan : currentMode(id) }

    /// The mode without plan mode: its own pick, else the last one for Codex. Never read from the file: a Bypass set elsewhere must not carry over here.
    private func currentMode(_ id: SessionID) -> SessionMode { picks[id]?.mode ?? lastPicks.mode ?? .manual }

    /// Picking another mode leaves plan mode.
    func pickMode(_ mode: SessionMode, for id: SessionID) async {
        await setPlanMode(mode == .plan, for: id)
        if mode != .plan { pick(for: id) { $0.mode = mode } }
    }

    // MARK: Model and effort

    func modelMenu(_ id: SessionID) -> ModelMenuContent {
        let current = model(of: id)
        let models = (catalog(of: id)?.models ?? []).map { ModelChoice(id: $0.id, name: $0.name, isCurrent: $0.id == current) }
        return ModelMenuContent(main: Array(models.prefix(3)), more: Array(models.dropFirst(3)),
                                efforts: efforts(ofModel: current, for: id), effort: effort(of: id))
    }

    /// Before Codex has run here, the list is the copy Codex keeps itself. Starts nothing.
    func prepareMenu(of id: SessionID?) async {
        guard let id, catalog(of: id) == nil, let home = home(of: id) else { return }
        let key = accountKey(of: id)
        let cached = await Task.detached(priority: .userInitiated) { CodexCatalog.cached(in: home) }.value
        if catalogs[key] == nil { catalogs[key] = cached }
    }

    private func catalog(of id: SessionID) -> CodexCatalog? { catalogs[accountKey(of: id)] }

    /// Never "Default" (ADR 0175).
    func modelName(of id: SessionID) -> String {
        let model = model(of: id)
        return catalog(of: id)?.model(model)?.name ?? model ?? "Model"
    }

    func pickedModel(_ id: SessionID) -> String? { picks[id]?.model }
    func pickModel(_ model: String, for id: SessionID) async { pick(for: id) { $0.model = model } }

    /// The effort, among those its model takes. Nil: not known.
    func effort(of id: SessionID) -> EffortChoice? {
        let wanted = picks[id]?.effort ?? record(id)?.effort ?? catalog(of: id)?.configEffort
        guard let model = catalog(of: id)?.model(model(of: id)), !model.efforts.isEmpty else {
            return wanted.map { EffortChoice(codex: .init(id: $0, summary: "")) }
        }
        return (model.efforts.first { $0.id == wanted } ?? model.efforts.first { $0.id == model.defaultEffort }).map(EffortChoice.init(codex:))
    }

    func pickEffort(_ effort: EffortChoice, for id: SessionID) async { pick(for: id) { $0.effort = effort.id } }

    /// The one picked here, else the one its last turn ran with. Nil: Codex's config decides.
    private func modelToSend(_ id: SessionID) -> String? { picks[id]?.model ?? record(id)?.model }

    /// The model it runs with, as far as it's known. A folder whose config names none gets Codex's own default.
    private func model(of id: SessionID) -> String? {
        let catalog = catalog(of: id)
        return modelToSend(id) ?? catalog?.configModel ?? catalog?.models.first(where: \.isDefault)?.id
    }

    private func record(_ id: SessionID) -> SessionRecord? { context.isDraft(id) ? nil : context.record(of: id) }

    /// What goes with the Session's next turn.
    func turnSettings(_ id: SessionID) -> CodexTurnSettings {
        let model = modelToSend(id)
        // Nothing picked and nothing run yet: Codex's own config, which may have changed since it was read here.
        let effort = model == nil && picks[id]?.effort == nil ? nil : effort(of: id)?.id
        let mode: CodexMode = switch currentMode(id) {
        case .auto: .auto
        case .bypass: .bypass
        case .manual, .acceptEdits, .plan: .manual
        }
        return CodexTurnSettings(mode: mode, model: model, effort: effort, plans: isPlanMode(id))
    }

    // MARK: Plan mode

    func isPlanMode(_ id: SessionID) -> Bool { picks[id]?.plans == true }

    /// With the next turn, and for this Session only.
    func setPlanMode(_ on: Bool, for id: SessionID) async {
        guard on != isPlanMode(id) else { return }
        picks[id, default: CodexPicks()].plans = on ? true : nil
    }

    func waitingPlan(of id: SessionID) async -> ProposedPlan? {
        guard isPlanMode(id), let file = sessions[id]?.file, let plan = await turns(in: file).waitingPlan, plan.id != picks[id]?.rejectedPlan else { return nil }
        return ProposedPlan(id: plan.id, text: plan.text)
    }

    func acceptanceSummary(in id: SessionID) -> String { "Start, in \(currentMode(id).name). \(summary(of: currentMode(id)))" }
    /// Without the one it goes on in anyway.
    func acceptanceModes(in id: SessionID) -> [SessionMode] { currentMode(id) == .manual ? [.auto] : [] }

    /// Codex ends the turn with the plan and waits for nothing (codex-facts): the answer is the next message, in the same words as its own TUI's.
    func answer(_ answer: PlanAnswer, to plan: ProposedPlan, in id: SessionID) async -> String? {
        switch answer {
        case .accept(let mode):
            await setPlanMode(false, for: id)
            // For this Session: the plan's, not a pick for the next ones.
            if let mode { picks[id, default: CodexPicks()].mode = mode }
            return "Implement the plan."
        case .revise(let words): return words.isEmpty ? "Keep planning." : words
        case .reject:
            picks[id, default: CodexPicks()].rejectedPlan = plan.id
            return nil
        }
    }

    // MARK: Picking

    /// Picks for one Session, and for the next ones too. Bypass holds only for this one (ADR 0183).
    func pick(for id: SessionID, _ change: (inout CodexPicks) -> Void) {
        var own = picks[id] ?? CodexPicks()
        change(&own)
        picks[id] = own
        var last = lastPicks
        let mode = last.mode
        change(&last)
        if last.mode?.isKeptAsLastPick == false { last.mode = mode }
        defaults.set(try? JSONEncoder().encode(last), forKey: "newCodexPicks")
    }

    private var lastPicks: CodexPicks {
        defaults.data(forKey: "newCodexPicks").flatMap { try? JSONDecoder().decode(CodexPicks.self, from: $0) } ?? CodexPicks()
    }

    func store(_ new: CodexCatalog, of key: AccountKey? = AccountKey(.codex)) {
        guard let key, new != catalogs[key], !new.models.isEmpty else { return }
        catalogs[key] = new
        defaults.set(Dictionary(uniqueKeysWithValues: catalogs.compactMap { key, value in (try? JSONEncoder().encode(value)).map { (key.text, $0) } }), forKey: "codexCatalogs")
    }
}

extension EffortChoice {
    init(codex effort: CodexCatalog.Effort) {
        level = EffortLevel(rawValue: effort.id)
        (id, summary) = (effort.id, effort.summary)
        name = level?.name ?? effort.id.prefix(1).uppercased() + effort.id.dropFirst()
    }
}
