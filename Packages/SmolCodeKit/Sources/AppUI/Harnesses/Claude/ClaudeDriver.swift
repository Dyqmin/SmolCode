import AppCore
import CommandSystem
import Foundation
import ReadModel
import Runners
import SessionIndex

/// Claude Code's side of what differs between harnesses (ADR 0222): its modes, plan mode included, its models per Account and its
/// efforts. A pick applies to the running process over the control channel, else at the next start as a flag (ADR 0103).
@MainActor @Observable
final class ClaudeDriver: HarnessDriver {
    let features: HarnessFeatures = [.changesModeDuringTurn, .cacheTimer, .knowsOtherProcesses, .recordsBranch,
                                     .rewindsToAnyMessage, .writesCallsAtOnce]

    let isAvailable = true

    @ObservationIgnored unowned var context: (any HarnessContext)! { didSet { mcp.context = context } }
    @ObservationIgnored private let mcp = ClaudeConnectors()
    var connectors: (any HarnessConnectors)? { mcp }
    var contextReport: (any HarnessContextReport)? { self }
    var remoteControl: (any HarnessRemoteControl)? { self }
    var fileRestore: (any HarnessFileRestore)? { fileRestorer ?? self }
    var planMode: (any HarnessPlanMode)? { self }
    var terminal: (any HarnessTerminal)? { self }
    /// Tests run Sessions on an in-memory process instead of the CLI.
    @ObservationIgnored var launcher: (any HeadlessLaunching)?
    @ObservationIgnored var terminalLauncher: (any TerminalLaunching)?
    @ObservationIgnored var fileRestorer: (any HarnessFileRestore)?
    @ObservationIgnored private let defaults: UserDefaults
    /// The Accounts' `projects` folders, read and watched.
    @ObservationIgnored private(set) var projects: [URL]
    @ObservationIgnored private let defaultProjects: URL
    @ObservationIgnored private var accounts = [AccountRecord.default(.claudeCode)]
    @ObservationIgnored private var watcher: ProjectsWatcher?
    @ObservationIgnored private var changed: ProjectsWatcher.Handler?
    /// New Sessions that got the last picks already.
    @ObservationIgnored private var begun: Set<SessionID> = []

    /// The models of drafts, for `--model`; none: the account's default (ADR 0060).
    private(set) var draftModels: [SessionID: String] = [:]
    /// Sessions that should be in plan mode at their next start (ADR 0072).
    private(set) var planModeWanted: Set<SessionID> = []
    /// The mode to go back to when plan mode is turned off.
    private(set) var modeBeforePlan: [SessionID: String] = [:]
    /// The last mode but Plan the CLI reported.
    @ObservationIgnored private var lastReported: [SessionID: String] = [:]
    /// The mode picked under the composer, for the next start (ADR 0103), kept across restarts (ADR 0156).
    var modeWanted: [SessionID: SessionMode] = [:] {
        didSet {
            guard modeWanted != oldValue else { return }
            defaults.set(Dictionary(uniqueKeysWithValues: modeWanted.map { ($0.key.rawValue, $0.value.rawValue) }),
                         forKey: "sessionModes")
        }
    }
    /// Bumped when a Session's effort is chosen (stored in UserDefaults, which isn't observed).
    private var effortVersion = 0
    /// The same for the model.
    private var modelVersion = 0
    @ObservationIgnored private let registry = CommandRegistry()
    @ObservationIgnored private let commandFiles = CommandFiles()
    /// Each Account's model list (ADR 0175), read at every headless start; kept across launches.
    private(set) var modelCatalogs: [Int64: ModelCatalog] = [:]

    init(defaults: UserDefaults, projects: URL) {
        (self.defaults, self.projects, defaultProjects) = (defaults, [projects], projects)
        modeWanted = ((defaults.dictionary(forKey: "sessionModes") as? [String: String]) ?? [:])
            .reduce(into: [:]) { all, e in if let mode = SessionMode(rawValue: e.value) { all[SessionID(e.key)] = mode } }
        modelCatalogs = (defaults.dictionary(forKey: "modelCatalogs") ?? [:]).reduce(into: [:]) { all, e in
            if let id = Int64(e.key), let data = e.value as? Data,
               let catalog = try? JSONDecoder().decode(ModelCatalog.self, from: data) { all[id] = catalog }
        }
        refreshBuiltIns()
    }

    // MARK: Its commands

    func commands(of id: SessionID) -> CommandRegistry { registry }

    func readCommands(repos: [URL], account: AccountRecord) {
        commandFiles.read(DiscoveryRoots.default(config: account.config, repos: repos)) { [weak self] in
            self?.registry.setEntries($0, for: .discovered)
            self?.refreshBuiltIns()
        }
    }

    /// The headless init event lists what really works headless for this CLI version. Kept, so the Picker knows it before a process runs.
    func learnCommands(from info: SystemInit) {
        let learned = BuiltInCommands.Learned(slashCommands: info.slashCommands, terminalSlashCommands: info.terminalSlashCommands,
                                              skills: info.skills, cliVersion: info.claudeCodeVersion)
        guard learned != learnedCommands else { return }
        if let data = try? JSONEncoder().encode(learned) { defaults.set(data, forKey: "builtInsLearned") }
        refreshBuiltIns()
    }

    private var learnedCommands: BuiltInCommands.Learned? {
        defaults.data(forKey: "builtInsLearned").flatMap { try? JSONDecoder().decode(BuiltInCommands.Learned.self, from: $0) }
    }

    private func refreshBuiltIns() {
        let fileBased = Set(registry.entries.filter(\.source.isFileBased).map(\.name))
        registry.setEntries(BuiltInCommands.entries(learned: learnedCommands, fileBased: fileBased), for: .builtIns)
    }

    // MARK: Its files

    var sources: [any TranscriptSource] { projects.map(ClaudeProjects.init) }
    func owns(_ file: URL) -> Bool { projects.contains { file.isInside($0) } }
    func sessionID(ofFile file: URL) -> SessionID? {
        file.pathExtension == "jsonl" ? SessionID(file.deletingPathExtension().lastPathComponent) : nil
    }

    func note(_ record: SessionRecord) {}
    func transcriptFile(of id: SessionID, record: SessionRecord?) -> URL? { record?.url }
    func ownLinesStart(in file: URL) -> ByteOffset { 0 }

    var writesMeanWork: Bool { true }

    /// FSEvents on every Account's `projects` folder.
    func startWatching(_ changed: @escaping ProjectsWatcher.Handler, working: @escaping @MainActor (Set<SessionID>) -> Void) {
        self.changed = changed
        watch()
    }

    private func watch() {
        guard let changed else { return }
        watcher?.stop()
        watcher = ProjectsWatcher(roots: projects, handler: changed)
        watcher?.start()
    }

    // MARK: Its Accounts (ADR 0109)

    func setAccounts(_ accounts: [AccountRecord]) -> Bool {
        self.accounts = accounts.isEmpty ? [.default(.claudeCode)] : accounts
        let folders = self.accounts.map(projects(of:))
        guard folders != projects else { return false }
        projects = folders
        watch()
        return true
    }

    /// The Default Account's can be set at launch (fixtures).
    func projects(of account: AccountRecord) -> URL { account.isDefault ? defaultProjects : account.config.projects }

    /// Where the CLI lists its running processes.
    var liveSessionFolders: [URL] { accounts.map(\.config.liveSessions) }

    func account(owning file: URL) -> AccountRecord? {
        let path = file.path
        return accounts.first { path.hasPrefix(projects(of: $0).resolvingSymlinksInPath().path + "/") }
    }

    func environment(of account: AccountRecord) -> [String: String] { account.config.environment }

    let accountTexts = HarnessAccountTexts(
        defaultFolder: "~/.claude", example: "~/.claude-work",
        folderHelp: "The CLI's folder for this login, settings and Sessions. If you already use it in the terminal, type it exactly as CLAUDE_CONFIG_DIR is set there (no symlink resolved, no slash added or removed): the CLI keeps the login per path, so another spelling shows as logged out. A new folder is filled by the CLI at the first run.",
        logOut: "claude auth logout")

    func problem(withAccountFolder path: String) -> String? { nil }

    func overridingCredentials(in environment: [String: String]) -> [String] { CredentialEnvironment.active(in: environment) }

    func loginStatus(of account: AccountRecord, services: RunnerServices) async throws -> AccountAuthStatus {
        guard let executable = services.executable else { throw HarnessRefusal(reason: "The claude command wasn't found.") }
        return try await AccountAuth.status(supervisor: services.supervisor, executable: executable, config: account.config,
                                            cwd: context.checksFolder, environment: services.environment.values)
    }

    /// `claude auth login` under the Account's folder, in Terminal: the CLI's own login, visible to the user. The script lives in the app's
    /// support folder, never in the config folder.
    func logIn(to account: AccountRecord, services: RunnerServices) async throws -> AccountLogin {
        guard let executable = services.executable else { throw LaunchError.claudeNotFound }
        let folder = context.checksFolder.deletingLastPathComponent().appending(path: "Login")
        let script = folder.appending(path: "log-in-\(account.id ?? 0).command")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try AccountAuth.loginScript(executable: executable, config: account.config).write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return .terminal(script: script)
    }

    // MARK: New Sessions

    func begin(_ id: SessionID) {
        guard begun.insert(id).inserted else { return }
        if let model = newSessionModel { draftModels[id] = model }
        if let effort = newSessionEffort { storeSessionEffort(effort, for: id) }
        if let mode = newSessionMode { modeWanted[id] = mode }
    }

    func commit(_ id: SessionID) {
        if let model = draftModels.removeValue(forKey: id) { storeSessionModel(model, for: id) }
    }

    func inherit(from parent: SessionID, to id: SessionID, as use: HarnessInheritance) {
        switch use {
        case .fork:
            guard let model = modelToInherit(from: parent) else { return }
            if context.isDraft(id) { draftModels[id] = model } else { storeSessionModel(model, for: id) }
        case .sideChat:
            if let model = modelToInherit(from: parent) { storeSessionModel(model, for: id) }
            if let mode = sideChatMode(of: parent) { modeWanted[id] = mode }
        case .nested(let model, let effort, let mode):
            if let model = model ?? childModelCeiling(parent) { storeSessionModel(model, for: id) }
            if let effort = effort.flatMap(EffortLevel.init) ?? currentEffort(parent) { storeSessionEffort(effort, for: id) }
            if let mode = mode ?? self.mode(of: parent) {
                if mode == .plan {
                    planModeWanted.insert(id)
                    let parentMode = self.mode(of: parent)
                    modeBeforePlan[id] = (parentMode == .plan ? modeAfterPlan(of: parent) : parentMode)?.cli  // no looser than its parent
                } else { modeWanted[id] = mode }
            }
        }
    }

    /// The mode a new side chat of `parent` starts in: the parent's, or for Plan the mode before it. A fork process starts in the
    /// CLI's default otherwise. The side chat answers on the side, and approving a plan belongs to the Session.
    func sideChatMode(of parent: SessionID) -> SessionMode? {
        guard let mode = mode(of: parent) else { return nil }
        guard mode == .plan else { return mode }
        return modeBeforePlan[parent].flatMap(SessionMode.init(cli:)) ?? modeWanted[parent]
    }

    /// The one chosen for the Session, else the one its replies came from (not `<synthetic>`, a local command's; ADR 0175).
    private func modelToInherit(from parent: SessionID) -> String? {
        if let chosen = sessionModel(parent) { return chosen }
        guard let model = context.record(of: parent)?.model, model.hasPrefix("claude-") else { return nil }
        return model
    }

    // MARK: Forks and rewinds

    /// The CLI cuts after any message.
    func forkPoint(of parent: SessionID, at message: String?, in file: URL?) async -> ForkPoint { ForkPoint(lastLine: message) }

    func forkPoint(atCall call: String, in file: URL) async -> ForkPoint? {
        await Task.detached { NestedSessions.uuid(ofCall: call, in: file) }.value.map { ForkPoint(lastLine: $0) }
    }

    func canRewind(_ id: SessionID) -> Bool { context.transcriptExists(id) }

    func rewindPoint(before index: Int, in transcript: TranscriptModel) async throws -> String {
        guard let line = transcript.anchor(before: index) else { throw HarnessRefusal(reason: RewindCoordinator.refusal) }
        return line
    }

    // MARK: Running

    /// A one-off `claude -p /usage`.
    func readPlanLimits(_ key: AccountKey, services: RunnerServices) async throws -> PlanLimits {
        guard let executable = services.executable else { throw LaunchError.claudeNotFound }
        let text = try await UsageCheck.run(supervisor: services.supervisor, executable: executable, cwd: context.checksFolder,
                                            environment: services.environment.values,
                                            accountEnvironment: context.account(key).config.environment)
        guard let limits = PlanLimits(usageText: text) else { throw HarnessRefusal(reason: "/usage answered in an unknown format") }
        return limits
    }

    func checkInstalled(_ services: RunnerServices) throws {
        guard launcher != nil || services.executable != nil else { throw LaunchError.claudeNotFound }
    }

    func prepareStart(of id: SessionID, services: RunnerServices) throws -> HarnessStart {
        let last = context.runtimes[id]?.claude, runner: HeadlessRunner
        if let last { runner = last } else if let launcher { runner = HeadlessRunner(launcher: launcher, lock: services.locks) } else {
            guard let executable = services.executable else { throw LaunchError.claudeNotFound }
            runner = HeadlessRunner(
                launcher: SupervisedHeadlessLauncher(
                    supervisor: services.supervisor, executable: executable,
                    environment: services.environment.values, accountEnvironment: context.account(of: id).config.environment),
                lock: services.locks)
        }
        runner.launchArguments = { [weak self] in self?.launchArguments(for: $0, terminal: false) ?? [] }
        runner.appTools = { [weak context] in context?.appTools(for: $0) ?? AppToolRegistry(servers: []) }
        // The runner keeps a rewind's launch until a prompt is sent.
        return HarnessStart(runner: runner, launch: context.pendingRewinds[id].map { .rewind(id, at: $0.anchor) } ?? nextLaunch(of: id, after: runner))
    }

    /// Resumed once it has a file (the terminal may have made it), else what was tried last, else a new Session or a fork.
    func nextLaunch(of id: SessionID, after runner: (any SessionRunner)?) -> SessionLaunch {
        if context.transcriptExists(id) { return .resume(id) }
        let last: SessionLaunch? = (runner as? HeadlessRunner)?.nextLaunch ?? (runner as? EmbeddedTerminalRunner)?.nextLaunch
        return last ?? context.pendingForks[id].map { .fork(id, from: $0.from, at: $0.point.lastLine) } ?? .new(id)
    }

    func connect(_ runtime: SessionRuntime, of id: SessionID) {
        runtime.onInit = { [weak self] in self?.learnCommands(from: $0) }
        runtime.onSyntheticText = { [weak context] in context?.handle(.localReply(id, $0)) }
        runtime.onNotLoggedIn = { [weak context] in context?.handle(.loginRequired(id)) }
        runtime.onPlanLimits = { [weak context] in context?.handle(.planLimitsLearned(id, $0)) }
        runtime.onPermissionMode = { [weak self] in self?.modeReported($0, of: id) }
    }

    func started(_ runtime: SessionRuntime, of id: SessionID) async -> HarnessStarted {
        // Its last process may have left a goal active, a fork's parent too (ADR 0226).
        let source = context.pendingForks[id]?.from ?? id
        if await Self.lastGoalMet(in: context.record(of: source)?.url) == false { try? await runtime.claude?.clearStoredGoal() }
        Task { await readModelCatalogAtStart(id) }
        return HarnessStarted()
    }

    func remember(_ started: HarnessStarted, of id: SessionID) {}

    func turnEnded(_ id: SessionID, _ result: TurnResult) {
        context.handle(.contextWindowsLearned(result.contextWindows))
    }

    /// A goal judged impossible ends like one that's met; only the file tells them apart (cli-facts, "Goals").
    func goalWasMet(in transcript: URL?) async -> Bool { await Self.lastGoalMet(in: transcript) ?? true }

    /// What the last check of a goal in the transcript found; nil: there was none.
    private static func lastGoalMet(in transcript: URL?) async -> Bool? {
        guard let transcript else { return nil }
        return await Task.detached {
            guard let handle = try? FileHandle(forReadingFrom: transcript), let size = try? handle.seekToEnd() else { return nil }
            defer { try? handle.close() }
            // A goal's last check can be a long turn ago.
            let tail: UInt64 = 16_000_000
            try? handle.seek(toOffset: size > tail ? size - tail : 0)
            return ((try? handle.readToEnd()) ?? nil).flatMap(GoalStatus.lastMet(in:))
        }.value
    }

    func rename(_ id: SessionID, to title: String) async { try? await context.runtimes[id]?.claude?.renameSession(title) }

    // MARK: What an agent may pick for a child

    func childMode(named name: String) -> SessionMode? { SessionMode(cli: name) }
    func childName(of mode: SessionMode) -> String { mode.cli }

    func childModel(_ asked: String, of parent: SessionID) -> String? {
        NestedSessionCoordinator.modelRank(asked) <= NestedSessionCoordinator.modelRank(childModelCeiling(parent)) ? asked : nil
    }

    func childEffort(_ asked: String, of parent: SessionID) -> String? {
        guard let effort = EffortLevel(rawValue: asked), let own = currentEffort(parent), effort.rank <= own.rank else { return nil }
        return effort.rawValue
    }

    /// The parent's model, for a child and as the ceiling of what Claude may pick.
    private func childModelCeiling(_ parent: SessionID) -> String? {
        modelToInherit(from: parent) ?? context.runtimes[parent]?.initInfo?.model
    }

    func childModels(of parent: SessionID) -> [ModelChoice] { Self.mainModels.map { ModelChoice(id: $0.alias, name: $0.name, isCurrent: false) } }
    func efforts(ofModel model: String?, for id: SessionID) -> [EffortChoice] { EffortLevel.allCases.map(EffortChoice.init) }
    func displayName(ofModel model: String) -> String { ModelName.display(model) }

    // MARK: Mode

    let modes = SessionMode.allCases
    let hasLongModeSummaries = false

    func summary(of mode: SessionMode) -> String {
        switch mode {
        case .auto: "Claude handles permission decisions"
        case .manual: "Always ask before making changes"
        case .acceptEdits: "Automatically accept all file edits"
        case .plan: "Create a plan before making changes"
        case .bypass: "Accepts all permissions — use with care"
        }
    }

    /// What the CLI reports while its process runs, else the mode wanted for the next start, else the one picked last in any
    /// Session (ADR 0156), else the last one its JSONL records. Nil: unknown (the CLI's default applies).
    func mode(of id: SessionID) -> SessionMode? {
        if let mode = runningMode(id) { return SessionMode(cli: mode) }
        if planModeWanted.contains(id) { return .plan }
        if let wanted = modeWanted[id] { return wanted }
        // No mode of its own: it starts in the one picked last (ADR 0156), so that's what it shows.
        if let last = newSessionMode { return last }
        guard id == context.selectedSessionID, let recorded = context.selectedSession?.permissionMode else { return nil }
        return SessionMode(cli: recorded)
    }

    /// Over the control channel while the process runs, else as `--permission-mode` at the next start. Plan goes through plan
    /// mode's own path (ADR 0072).
    func pickMode(_ mode: SessionMode, for id: SessionID) async {
        if mode == .plan { await setPlanMode(true, for: id); return }
        if planModeWanted.contains(id) || self.mode(of: id) == .plan { modeBeforePlan[id] = mode.cli; await setPlanMode(false, for: id) }
        modeWanted[id] = mode
        if mode.isKeptAsLastPick { defaults.set(mode.rawValue, forKey: "newSessionMode") }
        guard let rt = running(id), rt.permissionMode != mode.cli else { return }
        do { try await rt.claude?.setPermissionMode(mode.cli) } catch {
            context.handle(.failed("Couldn't switch to \(mode.name): \(error)"))
        }
    }

    /// The Session plans before changing anything: what the CLI reports while its process runs, else whether the next start
    /// enters plan mode.
    func isPlanMode(_ id: SessionID) -> Bool { runningMode(id).map { $0 == "plan" } ?? planModeWanted.contains(id) }

    /// Enters or leaves plan mode: over the control channel when the process runs, else at the next start
    /// (`--permission-mode plan`).
    func setPlanMode(_ on: Bool, for id: SessionID) async {
        let rt = running(id)
        if on {
            if let mode = mode(of: id), mode != .plan { modeBeforePlan[id] = mode.cli }
            planModeWanted.insert(id)
        } else {
            planModeWanted.remove(id)
        }
        guard let rt else {
            if !on { modeBeforePlan[id] = nil }
            return
        }
        let mode = on ? "plan" : (modeBeforePlan.removeValue(forKey: id) ?? "default")
        do { try await rt.claude?.setPermissionMode(mode) } catch {
            context.handle(.failed("Couldn't \(on ? "enter" : "leave") plan mode: \(error)"))
        }
    }

    /// Leaving plan by any path (an accepted plan, the phone) ends the wish to start in it.
    func planEnded(_ id: SessionID) { planModeWanted.remove(id) }
    func modeReported(_ mode: String, of id: SessionID) {
        if mode != "plan" {
            planEnded(id)
            (lastReported[id], modeBeforePlan[id]) = (mode, nil)
        } else if modeBeforePlan[id] == nil {  // turned on by Claude itself, or from the phone
            modeBeforePlan[id] = lastReported[id]
        }
    }

    /// Manual, the strictest, when it isn't known: a Session resumed in plan mode.
    func modeAfterPlan(of id: SessionID) -> SessionMode { modeBeforePlan[id].flatMap(SessionMode.init(cli:)) ?? .manual }

    private func running(_ id: SessionID) -> SessionRuntime? { context.runtimes[id].flatMap { $0.runner.isProcessRunning ? $0 : nil } }
    private func runningMode(_ id: SessionID) -> String? { running(id)?.permissionMode }

    // MARK: Effort

    func effort(of id: SessionID) -> EffortChoice? { currentEffort(id).map(EffortChoice.init) }

    func pickEffort(_ effort: EffortChoice, for id: SessionID) async {
        if let level = effort.level { await setEffort(level, for: id) }
    }

    /// The effort chosen for a Session, kept across restarts (`apply_flag_settings` lasts for the process).
    func sessionEffort(_ id: SessionID) -> EffortLevel? {
        ((defaults.dictionary(forKey: "sessionEfforts") as? [String: String])?[id.rawValue]).flatMap(EffortLevel.init)
    }

    private func storeSessionEffort(_ level: EffortLevel, for id: SessionID) {
        var all = (defaults.dictionary(forKey: "sessionEfforts") as? [String: String]) ?? [:]
        all[id.rawValue] = level.rawValue
        defaults.set(all, forKey: "sessionEfforts")
        effortVersion += 1
    }

    /// The chosen effort, else the one picked last in any Session, else the one the last reply ran at. Nil: the CLI's default.
    private func currentEffort(_ id: SessionID) -> EffortLevel? {
        _ = effortVersion
        if let chosen = sessionEffort(id) { return chosen }
        if let last = newSessionEffort { return last }  // what it starts with (ADR 0156)
        guard id == context.selectedSessionID else { return nil }
        return context.selectedSession?.effort.flatMap(EffortLevel.init)
    }

    func setEffort(_ level: EffortLevel, for id: SessionID) async {
        storeSessionEffort(level, for: id)
        defaults.set(level.rawValue, forKey: "newSessionEffort")
        guard let rt = running(id) else { return }
        do { try await rt.claude?.setEffort(level.rawValue) } catch {
            context.handle(.failed("Couldn't set the effort: \(error)"))
        }
    }

    // MARK: Model

    /// What `/model` offers (the CLI's own list, cli-facts). A full model ID can be typed as `/model <id>`.
    static let modelChoices: [(name: String, summary: String)] = [
        ("default", "The account's default model"), ("best", "The most capable model available"),
        ("sonnet", "Sonnet"), ("opus", "Opus"), ("haiku", "Haiku"), ("fable", "Fable"),
        ("sonnet[1m]", "Sonnet, 1M context"), ("opus[1m]", "Opus, 1M context"), ("fable[1m]", "Fable, 1M context"),
        ("opusplan", "Opus for planning, Sonnet otherwise"),
    ]

    /// The models the model menu offers first (aliases: the CLI resolves them to the latest of each family).
    private static let mainModels: [(alias: String, name: String)] = [("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku")]

    func modelMenu(_ id: SessionID) -> ModelMenuContent {
        let chosen = chosenModel(id), catalog = modelCatalog(for: id)
        // Not chosen here: the family of the model the last reply came from.
        let family = chosen ?? modelName(of: id).lowercased()
        let main = Self.mainModels.map { m in
            // With the Account's list known, the CLI's own name ("Opus 5.5", ADR 0175).
            ModelChoice(id: m.alias, name: catalog?.entry(m.alias)?.displayName ?? m.name,
                        isCurrent: chosen == m.alias || (chosen == nil && family.hasPrefix(m.alias)))
        }
        // The rest of `/model`'s list.
        let more = Self.modelChoices.filter { c in !Self.mainModels.contains { $0.alias == c.name } }.map { m in
            ModelChoice(id: m.name, name: m.name,
                        note: m.name == "default" ? defaultModelSummary(catalog) : m.summary.lowercased() == m.name ? nil : m.summary,
                        isCurrent: chosen == m.name || (chosen == nil && m.name == "default"))
        }
        return ModelMenuContent(main: main, more: more, efforts: efforts(ofModel: nil, for: id), effort: effort(of: id))
    }

    /// Each Account's list comes with its processes.
    func prepareMenu(of id: SessionID?) async {}

    /// Always with its version and never "Default" (ADR 0175): the chosen one (a draft's, or `/model`'s; none is `default`) as the
    /// Account's model list resolves it, else the last reply's.
    func modelName(of id: SessionID) -> String {
        var reply: String?
        if !context.isDraft(id), id == context.selectedSessionID, let raw = context.selectedSession?.model, !raw.isEmpty, raw != "<synthetic>" {
            reply = raw
        }
        return ModelName.label(chosen: chosenModel(id), catalog: modelCatalog(for: id), lastReply: reply)
    }

    func pickedModel(_ id: SessionID) -> String? { sessionModel(id) }

    func pickModel(_ name: String, for id: SessionID) async {
        defaults.set(name == "default" ? nil : name, forKey: "newSessionModel")
        if context.isDraft(id) {
            draftModels[id] = name == "default" ? nil : name
            return
        }
        storeSessionModel(name, for: id)
        // A running process switches now; otherwise `--model` applies when it starts.
        guard let rt = running(id) else { return }
        do { try await rt.claude?.setModel(name) } catch { context.handle(.failed("Couldn't switch the model: \(error)")) }
    }

    /// The alias or name the Session was set to (nil: not chosen here).
    private func chosenModel(_ id: SessionID) -> String? {
        context.isDraft(id) ? draftModels[id] : sessionModel(id)
    }

    /// The model chosen for a Session, kept across restarts (the CLI's `set_model` only lasts for the running process).
    func sessionModel(_ id: SessionID) -> String? {
        _ = modelVersion
        return (defaults.dictionary(forKey: "sessionModels") as? [String: String])?[id.rawValue]
    }

    func storeSessionModel(_ name: String, for id: SessionID) {
        var all = (defaults.dictionary(forKey: "sessionModels") as? [String: String]) ?? [:]
        all[id.rawValue] = name == "default" ? nil : name
        defaults.set(all, forKey: "sessionModels")
        modelVersion += 1
    }

    /// "More models"' line for `default`: which model that is, once the Account's list is known.
    private func defaultModelSummary(_ catalog: ModelCatalog?) -> String {
        guard let catalog else { return "The account's default model" }
        let name = ModelName.label(chosen: nil, catalog: catalog, lastReply: nil)
        return (catalog.settingsModel == nil ? "The plan's default: " : "Your settings' model: ") + name
    }

    /// The model list of the Session's Account, once any of its headless processes has started.
    private func modelCatalog(for id: SessionID) -> ModelCatalog? {
        modelCatalogs[context.account(of: id).id ?? 1]
    }

    func readModelCatalogAtStart(_ id: SessionID) async {
        guard let runner = running(id)?.claude else { return }
        let account = context.account(of: id).id ?? 1
        guard let catalog = try? await runner.modelCatalog() else { return }
        guard modelCatalogs[account] != catalog else { return }
        modelCatalogs[account] = catalog
        let stored = Dictionary(uniqueKeysWithValues: modelCatalogs.compactMap { key, value in
            (try? JSONEncoder().encode(value)).map { (String(key), $0) } })
        defaults.set(stored, forKey: "modelCatalogs")
    }

    // MARK: The last picks (ADR 0156)

    /// The model new Sessions start with: the one picked last, in any Session (nil: the default).
    private var newSessionModel: String? { defaults.string(forKey: "newSessionModel") }
    private var newSessionEffort: EffortLevel? { defaults.string(forKey: "newSessionEffort").flatMap(EffortLevel.init) }
    /// Plan and Bypass aren't kept (ADR 0156); a Bypass saved by an earlier version is ignored.
    var newSessionMode: SessionMode? {
        defaults.string(forKey: "newSessionMode").flatMap(SessionMode.init(rawValue:)).flatMap { $0.isKeptAsLastPick ? $0 : nil }
    }

    // MARK: Flags

    /// For each spawn: the Session's model, mode and effort, then its MCP choice (with the App tools for a headless process,
    /// ADR 0142).
    func launchArguments(for id: SessionID, terminal: Bool) -> [String] {
        (sessionModel(id).map { ["--model", $0] } ?? [])
            + (terminal ? terminalModeAndEffortArguments(for: id) : modeAndEffortArguments(for: id))
            + ClaudeConnectors.arguments(context.connectorChoice(for: id), appTools: terminal ? AppToolRegistry(servers: []) : context.appTools(for: id))
    }

    /// `--permission-mode`, `--effort` and the bypass option for each spawn (ADRs 0072, 0103). Bypass can only
    /// be switched to in a process launched with `--allow-dangerously-skip-permissions` (cli-facts); the flag by
    /// itself bypasses nothing.
    func modeAndEffortArguments(for id: SessionID) -> [String] {
        var args = ["--allow-dangerously-skip-permissions"]
        if planModeWanted.contains(id) { args += ["--permission-mode", "plan"] }
        else if let mode = modeWanted[id] ?? newSessionMode { args += ["--permission-mode", mode.flag] }
        // A Session with no effort or mode of its own starts with the ones picked last (ADR 0156).
        if let effort = sessionEffort(id) ?? newSessionEffort { args += ["--effort", effort.rawValue] }
        return args
    }

    /// The terminal's mode and effort (ADR 0165): it starts in the mode the menu shows, and gets the bypass
    /// option only in Bypass. The TUI shows a Bypass warning dialog whenever the option is passed, and its mode
    /// is switched in the TUI (⇧⇥), not over a control channel, so nothing else needs it.
    func terminalModeAndEffortArguments(for id: SessionID) -> [String] {
        var args: [String] = []
        if let mode = mode(of: id) {
            if mode == .bypass { args += ["--allow-dangerously-skip-permissions"] }
            args += ["--permission-mode", mode.flag]
        }
        if let effort = sessionEffort(id) ?? newSessionEffort { args += ["--effort", effort.rawValue] }
        return args
    }
}
