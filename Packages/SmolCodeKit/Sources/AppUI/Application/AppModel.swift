import AppCore
import AppKit
import CommandSystem
import Darwin
import Foundation
import Git
import GRDB
import Layouts
import Processes
import ReadModel
import Runners
import SessionIndex

/// Top-level state for one window. State flows down from the index (ADR 0005); views send intents up.
/// Launching and browsing spawn no process (principle 1).
@MainActor @Observable
public final class AppModel {
    public let paths: AppPaths
    public let store: SessionIndexStore
    @ObservationIgnored public let indexer: SessionIndexer
    public let layouts: LayoutStore
    public let toggles: ToggleState
    public let motion = MotionSettings()
    let activity = ActivityMonitor()
    let commands: CommandsModel
    /// The Sessions' pull requests and GitHub's word on them (ADR 0177).
    let pullRequests: PullRequestsModel
    /// Sessions Claude started from others (ADR 0205).
    let nested: NestedSessionsModel
    /// Plan limits, context windows and the usage reports.
    let usage: UsageStore
    /// The Connectors' statuses, switches, permissions and sign-ins (ADR 0229).
    let connectors: ConnectorStore
    /// New Sessions before their first prompt, and the folders of those without a transcript yet.
    let drafts: DraftStore
    /// A new Session's branch or worktree, made at its first prompt.
    @ObservationIgnored private(set) lazy var draftCheckout = DraftCheckoutCoordinator(
        drafts: drafts,
        foldersInUse: { [weak self] in self?.foldersInUse(except: $0) ?? [] },
        worktreeMade: { [weak self] in self?.worktrees.remember($0) })

    /// The sidebar's Workspaces, Sections and Sessions, and every change to them.
    @ObservationIgnored private(set) lazy var workspaces = WorkspaceStore(
        store: store, defaults: defaults, motion: motion,
        pool: { [weak self] in self?._servicesIfCreated?.pool },
        sidebarChanged: { [weak self] in self?.sidebarChanged($0) },
        readFailed: { [weak self] in self?.lastIndexError = String(describing: $0) })
    /// Which Sessions need the user, the sidebar's order, the badge, sounds and notifications.
    @ObservationIgnored private(set) lazy var attention = AttentionStore(
        store: store, workspaces: workspaces, activity: activity, nested: nested,
        signals: AttentionSignals(
            runtimes: { [weak self] in self?.runtimes ?? [:] },
            terminalCenter: { [weak self] in self?.terminals.center },
            terminals: { [weak self] in self.map { Set($0.terminals.runners.keys) } ?? [] },
            isStarting: { [weak self] in self?.prompts.starting[$0] != nil },
            goalNeedsUser: { [weak self] in if case .paused(_, needsUser: true)? = self?.goals[$0]?.state { true } else { false } },
            sideChatParents: { [weak self] in self?.sideChats.parents ?? [:] },
            selected: { [weak self] in self?.selectedSessionID }))
    /// Whose login each Session runs under, how each Account is logged in, and logging in.
    @ObservationIgnored private(set) lazy var accounts = AccountStore(
        store: store, workspaces: workspaces, harnesses: harnesses, usage: usage,
        needs: .init(
            services: { [weak self] in await self?.readyServices() },
            forkParent: { [weak self] in self?.pendingForks[$0]?.from },
            sessions: { [weak self] in self.map { Array($0.runtimes.keys) } ?? [] },
            stopIdleProcess: { [weak self] in await self?.processes.stopIfIdle($0) ?? true },
            show: { [weak self] in self?.processStatus = $0 }))
    /// Session search, when open, and which Sessions it starts with (ADR 0046).
    var sessionSearch: SessionSearchScope?
    /// The Find in Files dialog, over a folder (ADR 0118).
    var findInFilesRequest: FindInFilesRequest?
    /// `!` commands: they run, then go with a prompt.
    @ObservationIgnored private(set) lazy var shellCommands = ShellCommandStore(
        defaults: defaults, services: { [weak self] in self?.services }, onLongCommandEnd: { [weak self] in self?.attention.soundPlayer.play(.finished) })
    /// Whether the side pane shows its Files tab (ADRs 0112, 0194), and the files' data while the tab exists.
    var filesPanelOpen: Bool { toggles.sidePane.isShown(.filesPanel) }
    let files = FilesModel()

    func toggleFilesPanel() { toggles.sidePane.toggle(.filesPanel) }
    func showFilesPanel() { toggles.sidePane.show(.filesPanel) }

    /// The same for its Changes tab (ADR 0196).
    var changesPanelOpen: Bool { toggles.sidePane.isShown(.changes) }
    let changedFiles = FilesModel(kind: .changes)

    func toggleChangesPanel() { toggles.sidePane.toggle(.changes) }

    /// Side chats (ADR 0074).
    @ObservationIgnored private(set) lazy var sideChats = SideChatStore(
        store: store, indexer: indexer, pane: toggles.sidePane,
        needs: .init(selected: { [weak self] in self?.selectedSessionID },
                     canStart: { [weak self] in self?.canStartSideChat(from: $0) ?? false },
                     fork: { [weak self] in self?.makeSideChat($0, of: $1) ?? false },
                     send: { [weak self] in await self?.prompts.send($1, toSideChat: $0, promptRows: $2) ?? false },
                     rename: { [harnesses] in await harnesses.driver(of: $0).rename($0, to: $1) },
                     runtime: { [weak self] in self?.runtimes[$0] },
                     driver: { [harnesses] in harnesses.driver(of: $0) },
                     transcriptFile: { [weak self] in self?.transcriptURL(of: $0) },
                     lastRow: { [weak self] in self?.transcript?.sessionID == $0 ? self?.transcript?.rows.last?.firstOffset : nil },
                     wasStopped: { [weak self] in self?.commandNotes.wasStopped(command: $0, in: $1) == true },
                     show: { [weak self] in self?.processStatus = $0 }))

    public private(set) var selectedSession: SessionRecord?
    public private(set) var selectedSessionID: SessionID?
    /// The open transcript (nil when nothing is selected).
    var transcript: TranscriptModel? {
        didSet {
            // In-flight rows reconcile whenever the outline changes, on screen or not (the Changes view may be
            // showing when the reply lands; reconciling only from the transcript view left stale rows behind).
            guard let t = transcript else { return }
            let id = t.sessionID
            t.isStopped = { [weak self] in self?.commandNotes.wasStopped(command: $0, in: id) == true }
            t.onRowsChanged = { [weak self, weak t] rows in self?.runtimes[id]?.reconcile(with: rows, lines: t?.recentMessageLines ?? [:]) }
        }
    }
    public private(set) var indexing = false
    public private(set) var lastIndexError: String?

    /// The Sessions' headless processes: starting one, and stopping an idle one.
    @ObservationIgnored private(set) lazy var processes: RuntimeCoordinator = .init(
        store: store, harnesses: harnesses, accounts: accounts, draftCheckout: draftCheckout,
        needs: .init(services: { [weak self] in await self?.readyServices() },
                     commitDraft: { [weak self] in self?.commitDraft($0) },
                     folder: { [weak self] in self?.cwd(of: $0) },
                     follow: { [weak self] in self?.follow($0) },
                     rewindTaken: { [weak self] in self?.rewinds.taken($0) },
                     transcriptMoved: { [weak self] in await self?.transcriptMoved(to: $0, of: $1) },
                     started: { [weak self] in await self?.processStarted($0) },
                     stoppedIdle: { [weak self] in self?.remoteControl.processStopped($0) },
                     show: { [weak self] in self?.processStatus = $0 }))
    var runtimes: [SessionID: SessionRuntime] { processes.runtimes }
    /// Sending what the user writes.
    @ObservationIgnored private(set) lazy var prompts: PromptCoordinator = .init(
        harnesses: harnesses, processes: processes, composer: composer, nested: nested, commandNotes: commandNotes,
        needs: .init(selected: { [weak self] in self?.selectedSessionID },
                     transcript: { [weak self] in self?.openTranscript(of: $0) },
                     folder: { [weak self] in self?.cwd(of: $0) },
                     title: { [weak self] in self?.title(of: $0) ?? "" },
                     addingNestedNotes: { [weak self] in self?.nestedWork.adding(to: $0, for: $1) ?? ($0, []) },
                     askSideChat: { [weak self] prompt, id in
                         guard let self, sideChats.parents[id] != nil else { return false }
                         await sideChats.send(prompt, to: id)
                         return true
                     },
                     startWorked: { [weak self] in self?.forgetFailedStart() },
                     show: { [weak self] in self?.processStatus = $0 }))
    /// Working towards the goals.
    @ObservationIgnored private(set) lazy var goalWork: GoalCoordinator = .init(
        goals: goals, store: store, harnesses: harnesses, processes: processes, prompts: prompts, composer: composer, nested: nested, commandNotes: commandNotes,
        needs: .init(transcript: { [weak self] in self?.openTranscript(of: $0) },
                     runsInTerminal: { [weak self] in self?.terminals.isRunning($0) == true },
                     isClosing: { [weak self] in self?.services.pool.isClosing ?? true },
                     planResetText: { [weak self] in self?.planResetText(for: $0) },
                     show: { [weak self] in self?.processStatus = $0 }))
    /// Starting nested Sessions, and what they and their parents tell each other.
    @ObservationIgnored private(set) lazy var nestedWork: NestedSessionCoordinator = .init(
        nested: nested, store: store, defaults: defaults, harnesses: harnesses, accounts: accounts, workspaces: workspaces, attention: attention,
        activity: activity, drafts: drafts, draftCheckout: draftCheckout, forks: forks, processes: processes, prompts: prompts, goals: goals, sideChats: sideChats,
        needs: .init(selected: { [weak self] in self?.selectedSessionID },
                     transcript: { [weak self] in self?.openTranscript(of: $0) },
                     transcriptFile: { [weak self] in self?.transcriptURL(of: $0) },
                     folder: { [weak self] in self?.cwd(of: $0) },
                     title: { [weak self] in self?.title(of: $0) ?? "" },
                     services: { [weak self] in await self?.readyServices() },
                     pool: { [unowned self] in services.pool },
                     runsInTerminal: { [weak self] in self?.terminals.isRunning($0) == true }))
    /// The harnesses' TUIs, in the embedded terminal.
    @ObservationIgnored private(set) lazy var terminals: TerminalCoordinator = .init(
        harnesses: harnesses, processes: processes, draftCheckout: draftCheckout, rewinds: rewinds, defaults: defaults, toggles: toggles, motion: motion,
        needs: .init(selected: { [weak self] in self?.selectedSessionID },
                     services: { [weak self] in await self?.readyServices() },
                     commitDraft: { [weak self] in self?.commitDraft($0) },
                     folder: { [weak self] in self?.cwd(of: $0) },
                     wantsRemoteControl: { [weak self] in self?.remoteControl.wanted.contains($0) == true },
                     show: { [weak self] in self?.processStatus = $0 }))
    /// Following Sessions from the phone or the web.
    @ObservationIgnored private(set) lazy var remoteControl: RemoteControlCoordinator = .init(
        harnesses: harnesses, processes: processes,
        needs: .init(services: { [unowned self] in services },
                     isDraft: { [weak self] in self?.isDraft($0) == true },
                     runsInTerminal: { [weak self] in self?.terminals.isRunning($0) == true },
                     show: { [weak self] in self?.processStatus = $0 }))
    /// Plan mode and proposed plans.
    @ObservationIgnored private(set) lazy var plans: PlanCoordinator = .init(
        harnesses: harnesses, processes: processes, prompts: prompts, shellCommands: shellCommands, toggles: toggles, motion: motion,
        needs: .init(selected: { [weak self] in self?.selectedSessionID }, runsInTerminal: { [weak self] in self?.terminals.isRunning($0) == true }))
    /// The side pane's plain shells.
    @ObservationIgnored private(set) lazy var shells: ShellTerminalStore = .init(
        harnesses: harnesses, accounts: accounts, pane: toggles.sidePane,
        needs: .init(selected: { [weak self] in self?.selectedSessionID }, folder: { [weak self] in self?.cwd(of: $0) },
                     isDraft: { [weak self] in self?.isDraft($0) == true }, services: { [unowned self] in services }))
    /// The worktrees made for new Sessions.
    @ObservationIgnored private(set) lazy var worktrees: WorktreeCoordinator = .init(
        store: store, defaults: defaults, folder: paths.worktrees, drafts: drafts, workspaces: workspaces,
        needs: .init(isRunning: { [weak self] in self?.isRunning($0) == true },
                     hasTerminal: { [weak self] in self?.shells.isOpen(in: $0) == true }))
    /// Forks before their first prompt.
    @ObservationIgnored private(set) lazy var forks: ForkCoordinator = .init(
        store: store, harnesses: harnesses, drafts: drafts, workspaces: workspaces, composer: composer,
        needs: .init(folder: { [weak self] in self?.cwd(of: $0) },
                     transcriptFile: { [weak self] in self?.transcriptURL(of: $0) },
                     newSession: { [unowned self] in startNewSession(folder: $0, section: $1) },
                     select: { [weak self] in self?.select($0) },
                     show: { [weak self] in self?.processStatus = $0 }))
    var pendingForks: [SessionID: PendingFork] { forks.pending }
    /// Rewind and edit.
    @ObservationIgnored private(set) lazy var rewinds: RewindCoordinator = .init(
        harnesses: harnesses, processes: processes, composer: composer, goals: goals, commandNotes: commandNotes,
        needs: .init(selected: { [weak self] in self?.selectedSessionID },
                     transcript: { [weak self] in self?.openTranscript(of: $0) },
                     folder: { [weak self] in self?.cwd(of: $0) },
                     services: { [weak self] in await self?.readyServices() },
                     runsInTerminal: { [weak self] in self?.terminals.isRunning($0) == true },
                     processStopped: { [weak self] in self?.remoteControl.processStopped($0) },
                     send: { [weak self] in await self?.sendEdited($0, images: $1, in: $2) },
                     message: { [weak self] in self?.processStatus },
                     show: { [weak self] in self?.processStatus = $0 }))
    var pendingRewinds: [SessionID: PendingRewind] { rewinds.pending }
    /// What became of commands the agent left running.
    @ObservationIgnored private(set) lazy var commandNotes = CommandNotesStore(defaults: defaults)
    var processStatus: String?

    /// Closes the error banner (its ×).
    func dismissProcessStatus() { processStatus = nil }
    /// A Session started, or took a message: why one couldn't before is history.
    func forgetFailedStart() {
        if processStatus?.hasPrefix("Couldn't start") == true || processStatus?.hasPrefix("Couldn't run") == true { processStatus = nil }
    }
    @ObservationIgnored var activationObserver: NSObjectProtocol?
    @ObservationIgnored var resignObserver: NSObjectProtocol?
    /// What's typed in the composer, and what waits there to go with the next message.
    @ObservationIgnored private(set) lazy var composer = ComposerStore(onError: { [weak self] in self?.processStatus = $0 })
    /// The composer's mic (ADR 0062), made on first use.
    @ObservationIgnored private var _dictation: DictationModel?
    var dictation: DictationModel {
        if let d = _dictation { return d }
        let d = DictationModel(modelsFolder: paths.models)
        d.onText = { [weak self] in self?.composer.insert = $0 }
        d.onError = { [weak self] in self?.processStatus = $0 }
        _dictation = d
        return d
    }
    /// The selected Session's changed files: read when it's selected, after each turn, and while the Changes tab
    /// shows them (ADR 0145).
    var changes: [FileChange]? {
        didSet { changesVersion += 1 }
    }
    /// Bumped when `changes` is set (cheaper to watch than the edits themselves).
    private(set) var changesVersion = 0
    /// The model Picker (`/model` with no argument).
    var showModelPicker = false
    /// The Worktrees sheet (Session ▸ Worktrees…, ADR 0061).
    var showWorktrees = false
    /// Another copy of the app holds the instance lock. This copy never reaps or audits.
    public private(set) var otherInstanceRunning = false
    @ObservationIgnored private var instanceLock: InstanceLock?
    /// True when this copy may reap and audit (it holds the instance lock).
    var ownsProcesses: Bool { instanceLock != nil }
    /// The started model, for the app delegate's quit handling. One window, one model.
    static weak var current: AppModel?
    /// The debug inspector (⌥⌘I).
    var showDebug: Bool {
        get { toggles.panel(.debugPanel).open }
        set { toggles.panel(.debugPanel).open = newValue }
    }
    /// The goals (ADR 0226).
    @ObservationIgnored private(set) lazy var goals = GoalsModel(defaults: defaults)
    /// The Session whose Rename dialog is open, and the name in its field.
    var renamingSession: SessionID?
    var renameText = ""
    /// Process services, created on first use: launching and browsing spawn nothing (principle 1).
    @ObservationIgnored private var _services: RunnerServices?
    var _servicesIfCreated: RunnerServices? { _services }
    /// `services` once the shell's `PATH` is read (ADR 0171): use it, not `services`, before spawning.
    func readyServices() async -> RunnerServices { await services.ready() }

    var services: RunnerServices {
        if let s = _services { return s }
        let s = RunnerServices(support: paths.support)
        s.locks.registry.directories = harnesses.liveSessionFolders
        _services = s
        return s
    }

    @ObservationIgnored private var selectionObservation: AnyDatabaseCancellable?
    /// Where the app's own settings live: `.standard` in the app, a fresh store in tests, so picks saved by one
    /// run or test never leak into another.
    @ObservationIgnored let defaults: UserDefaults
    /// The harnesses, one driver each (ADRs 0222, 0223). Shared code goes through `driver(of:)`.
    @ObservationIgnored let harnesses: HarnessRegistry
    static let unsortedLimit = 300

    public init(paths: AppPaths = .standard, inMemoryIndex: Bool = false, defaults: UserDefaults = .standard) throws {
        self.paths = paths
        self.defaults = defaults
        // Files was a panel of its own until ADR 0194: the side pane starts as it was left.
        for (old, new) in [("filesPanelOpen", "sidePaneOpen"), ("filesPanelWidth", "sidePaneWidth")]
        where defaults.object(forKey: new) == nil {
            if let value = defaults.object(forKey: old) { defaults.set(value, forKey: new) }
        }
        toggles = ToggleState(defaults: defaults, remembering: [.sidePane])
        toggles.asidesHidden = [environmentCardAside]  // off until asked for (ADR 0199)
        commands = CommandsModel(defaults: defaults)
        store = inMemoryIndex ? try SessionIndexStore() : try SessionIndexStore(path: paths.indexDatabase.path)
        let accounts = (try? store.accounts()) ?? []
        harnesses = HarnessRegistry(defaults: defaults, paths: paths, accounts: accounts,
                                    threads: (try? store.threadSessions()) ?? [:])
        indexer = SessionIndexer(store: store, projectsRoots: harnesses.indexedFolders.projects, codexHomes: harnesses.indexedFolders.codexHomes)
        pullRequests = PullRequestsModel(store: store)
        nested = NestedSessionsModel(store: store)
        usage = UsageStore(defaults: defaults)
        drafts = DraftStore(store: store, defaults: defaults, scratch: paths.scratch)
        connectors = ConnectorStore(defaults: defaults, support: paths.support, readsStatuses: !inMemoryIndex)
        layouts = LayoutStore(folder: paths.layouts)
        harnesses.attach(to: self)
        connectors.needs = .init(services: { [weak self] in await self?.readyServices() }, sessions: { [weak self] in self?.connectorSessions(at: $0) ?? [] },
                                 stopIdleProcess: { [weak self] in await self?.processes.stopIfIdle($0) ?? true },
                                 message: { [weak self] in self?.processStatus }, show: { [weak self] in self?.processStatus = $0 })
    }

    /// Starts observing the index, the file watcher and background indexing. Spawns no process.
    public func start() {
        AppModel.current = self
        workspaces.start()
        layouts.startWatching()
        let indexer = indexer
        let store = store
        activity.ownProcesses = { [weak self] in
            guard let self else { return [] }
            // A Runner touches `lastActivity` when its process exits.
            let recent = ContinuousClock.now - .seconds(ActivityMonitor.ownExitGrace)
            return Set(runtimes.filter { $0.value.runner.isProcessRunning || $0.value.runner.lastActivity > recent }.map(\.key)
                + terminals.runners.filter { $0.value.isProcessRunning || $0.value.lastActivity > recent }.map(\.key))
        }
        activity.sessionID = { [weak self] in self?.harnesses.sessionID(workingIn: $0) }
        activity.setRegistryFolders(harnesses.liveSessionFolders)
        activity.start()
        attention.start()
        pullRequests.shellPATH = { [weak self] in self?._servicesIfCreated?.environment.values["PATH"] }
        pullRequests.start()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.accounts.recheckPendingLogins()
                self?.attention.update()
                self?.pullRequests.appBecameActive()
            }
        }
        // Whether the app is active isn't observable.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.attention.update() }
        }
        watchTranscripts()
        Task { await indexInBackground() }
        // Orphans from a crash are killed (start time checked) and leaks audited. Reaping spawns nothing.
        // Only the copy holding the instance lock may reap: the audit would kill another copy's processes.
        do {
            // A perf or screenshot copy (`-viewOnlyCopy YES`, scripts/dev/perf) runs beside the user's own: it takes no
            // lock, so it never reaps or audits processes, and shows its window anyway.
            if !defaults.bool(forKey: "viewOnlyCopy") {
                instanceLock = try InstanceLock.acquire(file: paths.instanceLock)
                otherInstanceRunning = instanceLock == nil
            }
        } catch {
            processStatus = "Couldn't check for another running copy (\(error)); skipped the reap and audit."
        }
        if otherInstanceRunning {
            processStatus = "Another copy of \(AppIdentity.name) is running; skipped the reap and audit."
        } else if ownsProcesses {
            Task { processStatus = await services.reapAndAudit() }
        }
        // Debugging: `-newSessionIn FOLDER` starts a draft, with Codex if `-newSessionHarness codex`.
        if let path = defaults.string(forKey: "newSessionIn") { startNewSession(folder: URL(fileURLWithPath: path)) }
        // Debugging and memory tests: `-openSession <id>` opens a Session at launch.
        if let id = defaults.string(forKey: "openSession") { select(SessionID(id)) }
        ResizeBench.startIfAsked()
        PanelBench.startIfAsked(self)
        SwitchBench.startIfAsked()
    }

    // MARK: Observation

    /// The sidebar was read again: what's kept from the index is stale, and Accounts or repos may have changed.
    private func sidebarChanged(_ snapshot: SidebarSnapshot) {
        storedCwd = [:]
        accounts.forgetStored()
        accountsChanged(snapshot.accounts)
        let repos = snapshot.sections.compactMap(\.record.repoPath).map { URL(fileURLWithPath: $0) }
        harnesses.readCommands(repos: repos) { self.accounts.workspaceAccount($0) }
    }

    /// The Accounts changed: read and watch their folders. Spawns nothing.
    private func accountsChanged(_ accounts: [AccountRecord]) {
        guard harnesses.setAccounts(accounts) else { return }
        activity.setRegistryFolders(harnesses.liveSessionFolders)
        _servicesIfCreated?.locks.registry.directories = harnesses.liveSessionFolders
        let indexer = indexer, folders = harnesses.indexedFolders
        Task {
            await indexer.setFolders(projects: folders.projects, codexHomes: folders.codexHomes)
            await indexInBackground()
        }
    }

    /// Follows every harness's transcripts as they change.
    func watchTranscripts() {
        let indexer = indexer
        harnesses.startWatching { [weak self] urls in
            Task { @MainActor in self?.activity.transcriptsChanged(urls) }
            Task { _ = try? await indexer.filesChanged(urls, open: await self?.selectedSessionID) }
        } working: { [weak self] in self?.activity.setReported($1, of: $0) }
    }

    private func observeSelection() {
        guard let id = selectedSessionID else {
            selectionObservation = nil
            selectedSession = nil
            return
        }
        let observation = ValueObservation.tracking { db in try SessionRecord.fetchOne(db, key: id.rawValue) }.removeDuplicates()
        selectionObservation = observation.start(in: store.db, scheduling: .async(onQueue: .main)) { _ in } onChange: { [weak self] record in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Views show nothing an append moves on its own; the transcript gets the size.
                if record?.ignoringAppends != self.selectedSession?.ignoringAppends { self.selectedSession = record }
                self.sideChats.follow(root: record?.rootUuid)
                if let record, record.id == self.selectedSessionID?.rawValue, self.has(.movesTranscripts, record.sessionID) {
                    let driver = self.driver(of: record.sessionID)
                    driver.note(record)
                    if let file = driver.transcriptFile(of: record.sessionID, record: record) {
                        Task { await self.showMovedTranscript(file, of: record.sessionID) }
                    }
                }
                if let record, let transcript = self.transcript, transcript.sessionID.rawValue == record.id {
                    if transcript.preview != nil {
                        self.replaceForkPreview(transcript, path: record.path)
                    } else {
                        Task { await transcript.refresh(size: record.size) }
                    }
                }
            }
        }
    }

    // MARK: Indexing

    /// Cold or warm scan, then the idle metadata pass, off the main actor.
    func indexInBackground() async {
        indexing = true
        defer { indexing = false }
        do {
            _ = try await indexer.scan()
            _ = try await indexer.consumeDirty()
        } catch {
            lastIndexError = String(describing: error)
        }
        // Indexing churns through many short-lived buffers. Hand the freed pages back so the steady-state
        // footprint reflects what's on screen, not the launch work (principles.md, memory budget).
        malloc_zone_pressure_relief(nil, 0)
    }

    // MARK: Intents

    public func select(_ id: SessionID?) {
        guard id != selectedSessionID else { return }
        let left = selectedSessionID
        selectedSessionID = id
        let record = id.flatMap { try? store.session($0) }
        if let id, let record { driver(of: id).note(record) }
        shells.selectionChanged(from: left)
        // A fork from a message needs headless (`--resume-session-at` is `-p` only), so it opens in the composer.
        toggles.select(id.map { (terminals.isDefault && pendingForks[$0]?.point.lastLine == nil && hasTerminal($0)) || terminals.isRunning($0) ? 1 : 0 } ?? 0,
                       in: "mainSurface")
        if let id { attention.markReviewed(id) }
        transcript?.stopWatching()
        transcript = nil
        changes = nil
        observeSelection()
        sideChats.selectionChanged()
        guard let id else { return }
        guard let record else {
            if let fork = pendingForks[id], let parentURL = transcriptURL(of: fork.from) {
                // A fork before its first prompt shows the conversation it starts with: its parent's (ADR 0176).
                let t = TranscriptModel(sessionID: id, fileURL: parentURL, preview: .init(parent: fork.from, through: fork.point.lastLine))
                t.forkParentTitle = title(of: fork.from)
                transcript = t
                Task { await t.refresh() }
            } else if drafts.newSessions[id] != nil || drafts[id] != nil {  // a new Session: its JSONL appears with the first prompt
                let file = driver(of: id).transcriptFile(of: id, record: nil)
                transcript = TranscriptModel(sessionID: id, fileURL: file ?? draftTranscriptURL(id))
                if file != nil, let transcript { Task { await transcript.refresh() } }  // not in the index yet
            } else {
                selectedSessionID = nil  // unknown ID (not indexed, not new): nothing to show
                observeSelection()
            }
            return
        }
        let url = driver(of: id).transcriptFile(of: id, record: record) ?? record.url
        let t = TranscriptModel(sessionID: id, fileURL: url)
        if record.rootUuid != nil, !record.isSideChat, let origin = try? store.forkOrigin(of: id) {
            t.forkOrigin = origin
            t.forkParentTitle = title(of: origin.parent)
        }
        transcript = t
        if let rewind = pendingRewinds[id] { t.hide(rewind.hidden) }
        rewinds.selected(id)
        Task { await t.refresh() }
        t.startWatching()
        Task { _ = try? await indexer.consume(id) }
    }

    /// A Session's transcript file: the index's path, else where a new Session's will be.
    func transcriptURL(of id: SessionID) -> URL? {
        driver(of: id).transcriptFile(of: id, record: (try? store.session(id)) ?? nil) ?? drafts.newSessions[id].map { transcriptURL(cwd: $0, id: id) }
    }

    /// The fork's first prompt made its file (ADR 0176): its own transcript replaces the parent's preview once it's
    /// read, so the conversation doesn't blink out.
    private func replaceForkPreview(_ preview: TranscriptModel, path: String) {
        guard let parent = preview.preview?.parent, !preview.isBeingReplaced else { return }
        preview.isBeingReplaced = true
        let t = TranscriptModel(sessionID: preview.sessionID, fileURL: URL(fileURLWithPath: path))
        // The parent is known here; the index's guess could pick an older Session with the same prompts. It may not have read the
        // fork's lines yet: what the preview shows is what was copied.
        let shown = preview.rows.compactMap { if case .prompt(let uuid?, _) = $0 { uuid } else { nil } }
        let copied = ((try? store.forkOrigin(of: t.sessionID)) ?? nil)?.copiedPrompts ?? []
        t.forkOrigin = ForkOrigin(parent: parent, copiedPrompts: copied.union(shown))
        t.forkParentTitle = preview.forkParentTitle
        Task {
            await t.refresh()
            guard transcript === preview else { return }
            transcript = t
            t.startWatching()
        }
    }

    /// The "Forked from" line's link (ADR 0176): opens the parent, in its Workspace.
    func openForkParent(_ parent: SessionID) {
        if let ws = (try? store.assignment(of: parent))??.workspaceId, ws != workspaces.currentID { workspaces.switchTo(ws) }
        select(parent)
    }

    /// `[title](#session-<id>)` in a reply opens that Session.
    func openSessionLink(_ url: URL) -> Bool {
        guard url.scheme == nil, let id = url.fragment.flatMap({ $0.hasPrefix("session-") ? SessionID(String($0.dropFirst(8))) : nil }),
              nested.parents[id.rawValue] != nil || (try? store.session(id)) != nil else { return false }
        openForkParent(id)
        return true
    }

    // MARK: Running (headless, ADR 0027)

    /// The JSONL path the CLI will use: `<projects>/<cwd with non-alphanumerics as "-">/<id>.jsonl` (cli-facts).
    static func transcriptURL(projects: URL, cwd: URL, id: SessionID) -> URL {
        let encoded = String(cwd.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return projects.appending(path: encoded).appending(path: "\(id.rawValue).jsonl")
    }

    /// The same under the Session's Account.
    func transcriptURL(cwd: URL, id: SessionID) -> URL {
        Self.transcriptURL(projects: harnesses.claude.projects(of: accounts.account(of: id)), cwd: cwd, id: id)
    }

    /// Starts a new Session in `cwd`. Nothing runs until the first prompt is sent.
    func newSession(in cwd: URL) {
        startNewSession(folder: cwd)
    }

    // MARK: New Sessions and their folders (ADR 0047)

    /// Opens a new Session in the composer. Its folder (nil: No folder) and Section stay a draft, changeable in
    /// the composer, until the first prompt is sent.
    @discardableResult
    func startNewSession(folder: URL?, section: Int64? = nil) -> SessionID {
        let id = SessionLaunch.newSession().sessionID
        drafts.begin(id, folder: folder, section: section)
        harnesses.begin(id, with: harnesses.lastPicked)
        accounts.begin(id, with: harness(of: id))
        select(id)
        return id
    }

    /// The top bar's + and ⌘N: preselects the folder picked last in this Workspace (ADR 0185).
    func newSessionFromTopBar() {
        startNewSession(folder: drafts.preselectedFolder(in: workspaces.currentID))
    }

    /// A Section's +: the Section's remembered folder, else its repo; the Session files into that Section.
    func newSession(inSection section: SectionRecord) {
        startNewSession(folder: (section.defaultFolder ?? section.repoPath).map { URL(fileURLWithPath: $0) }, section: section.id)
    }

    /// Changes a draft's folder (the composer's folder chip). The transcript path follows the folder.
    func setDraftFolder(_ folder: URL?, for id: SessionID) {
        guard drafts.setFolder(folder, for: id, in: workspaces.currentID) else { return }
        if selectedSessionID == id { transcript = TranscriptModel(sessionID: id, fileURL: draftTranscriptURL(id)) }
    }

    /// Where a draft's transcript will appear (a path that doesn't exist yet for No folder).
    private func draftTranscriptURL(_ id: SessionID) -> URL {
        drafts.newSessions[id].map { transcriptURL(cwd: $0, id: id) }
            ?? paths.support.appending(path: "Drafts/\(id.rawValue).jsonl")
    }

    /// Fixes a draft before its first launch: No folder gets its own scratch folder (in the app's support
    /// folder, never under ~/.claude), and the Session is filed: into the Section it was started from, else into
    /// the folder's Section (created when missing), else into "No folder".
    func commitDraft(_ id: SessionID) {
        forks.file(id)
        guard let (draft, cwd) = drafts.commit(id, in: workspaces.currentID) else { return }
        driver(of: id).commit(id)
        if selectedSessionID == id, draft.folder == nil || draft.worktreePath != nil {
            transcript = TranscriptModel(sessionID: id, fileURL: transcriptURL(cwd: cwd, id: id))
        }
        guard let ws = workspaces.currentID else { return }
        if let section = draft.sectionID {
            workspaces.moveSession(id, toSection: section)
            try? store.setDefaultFolder(draft.folder.map { PathNormalizer.normalize($0.path) }, ofSection: section)
        } else if let folder = draft.folder {
            let path = PathNormalizer.normalize(folder.path)
            if (try? store.sections(of: ws).first(where: { $0.repoPath == path })) == nil { try? store.addRepo(path, to: ws) }
            if let section = try? store.sections(of: ws).first(where: { $0.repoPath == path }), let sid = section.id {
                workspaces.moveSession(id, toSection: sid)
            }
        } else if let section = try? store.customSection(named: DraftStore.noFolderSectionName, in: ws), let sid = section.id {
            workspaces.moveSession(id, toSection: sid)
        }
    }

    /// The Session's transcript, if it's the open one.
    func openTranscript(of id: SessionID) -> TranscriptModel? { transcript?.sessionID == id ? transcript : nil }

    /// An edited message may have been a goal.
    private func sendEdited(_ text: String, images: [PromptImage], in id: SessionID) async {
        if text.hasPrefix("/goal ") { return await goalWork.set(String(text.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines), for: id) }
        await prompts.send(text, images: images, to: id)
    }

    /// A Session's name for UI copy: the one given in the app (ADR 0187), else its title, else its first prompt.
    func title(of id: SessionID) -> String {
        workspaces.sidebar.names[id.rawValue] ?? (try? store.session(id))??.displayName ?? "Session"
    }

    /// The open Session's name; nil before its first prompt.
    var selectedSessionName: String? { selectedSession.map { workspaces.sidebar.names[$0.id] ?? $0.displayName } }

    /// Opens the Rename dialog with the Session's name filled in.
    func startRenaming(_ id: SessionID) {
        renameText = title(of: id)
        renamingSession = id
    }

    /// Names a Session in the app only; nil or blank goes back to its own title (ADR 0187).
    func renameSession(_ id: SessionID, to name: String?) {
        do { try store.renameSession(id, to: name) } catch { processStatus = "Couldn't rename the Session: \(error.localizedDescription)" }
    }

    /// A Session can be forked once its transcript exists (not a new or pending Session).
    func canFork(_ id: SessionID?) -> Bool {
        guard let id else { return false }
        // The selected Session's row is observed already: the menu bar asks on every update.
        if selectedSession?.id == id.rawValue { return true }
        return (try? store.session(id)) != nil || (drafts.newSessions[id] != nil && transcriptExists(id))
    }

    func runtime(for id: SessionID?) -> SessionRuntime? { id.flatMap { runtimes[$0] } }

    var selectedRuntime: SessionRuntime? { runtime(for: selectedSessionID) }

    /// Sends a prompt to the selected Session. False: it didn't go out.
    @discardableResult
    func send(_ prompt: String, images: [PromptImage] = []) async -> Bool {
        guard let id = selectedSessionID else { return false }
        return await prompts.send(prompt, images: images, to: id)
    }

    /// Side chats can start from a Session whose transcript exists and that runs headless.
    private func canStartSideChat(from id: SessionID) -> Bool { canFork(id) && pendingForks[id] == nil && drafts[id] == nil }

    private func makeSideChat(_ id: SessionID, of parent: SessionID) -> Bool {
        guard let cwd = cwd(of: parent) else { return false }
        // On its Session's model, in its mode, as the desktop app's side chats (cli-facts). For Codex without a last turn: as far as
        // the conversation is, in the middle of a turn too (ADR 0220).
        forks.begin(id, from: parent, in: cwd, as: .sideChat)
        return true
    }

    func interrupt() async {
        if let id = selectedSessionID { goalWork.stoppedByUser(id) }
        await selectedRuntime?.interrupt()
    }

    /// Runs a command typed in the composer: `.prompt` handlers go to the Runner as a message, in the harness's spelling
    /// (it expands skills and custom commands itself); `.terminalFallback` runs it in the terminal,
    /// between turns only (ADR 0014).
    func run(_ entry: CommandEntry, args: String) async {
        let line = SlashCommandRules.serialize("/" + entry.name, args: args)
        // One picked before the Session's agent changed: the new one may have it too.
        guard commands(of: selectedSessionID)?.entries.contains(where: { $0.id == entry.id && $0.handler == entry.handler }) == true else {
            return await sendTyped(line)
        }
        commands.noteUsed(entry)
        switch entry.handler {
        case .prompt(let word): await send(SlashCommandRules.serialize(word, args: args))
        case .operation(let operation): if let id = selectedSessionID { await prompts.perform(operation, line, args: args, in: id, isDraft: isDraft(id)) }
        case .terminalFallback: if let id = selectedSessionID { await terminals.run(line, in: id) }
        case .intent(.switchModel):
            if args.isEmpty { showModelPicker = true } else { await switchModel(to: args) }
        case .nativeView(.context): await showContextReport()
        case .nativeView(.usage): await showUsageReport()
        case .nativeView(.mcp): connectors.editor = selectedSessionID.map(MCPEditorRequest.init)
        case .intent(.planMode): if let id = selectedSessionID { await plans.command(args, in: id) }
        case .intent(.sideChat): if let id = selectedSessionID { await sideChats.btw(args, in: id) }
        case .intent(.goal): if let id = selectedSessionID { await goalWork.command(args, in: id) }
        case .intent, .nativeView: processStatus = "Couldn't run /\(entry.name): not available yet."
        }
    }

    /// Sends text that may start with `/name`: a known fallback command goes to the terminal; an unknown
    /// `/word` (no further slash, so not a path) goes to the terminal too (commands.md); anything else is a prompt.
    func sendTyped(_ text: String) async {
        if let id = selectedSessionID { drafts.setTask(text, for: id) }
        if text.hasPrefix("/"), let commands = commands(of: selectedSessionID) {
            if let (entry, args) = SlashCommandRules.split(text, commands) {
                await run(entry, args: args)
                return
            }
            let token = text.dropFirst().prefix { !$0.isWhitespace }
            if let id = selectedSessionID, hasTerminal(id), !token.isEmpty, !token.contains("/") {
                await terminals.run(text, in: id)
                return
            }
        }
        // Finished `!` commands go with the prompt, in the TUI's tags (ADR 0068); diff comments in the
        // desktop app's format (ADR 0071).
        // Quotes go in front of the message in the desktop app's format (ADR 0110).
        // Code comments go before the message, also in the desktop app's format (ADR 0114).
        // Images go first, as image blocks (ADR 0170).
        guard let id = selectedSessionID else { return }
        let images = composer.takeImages(for: id)
        await send(shellCommands.take(into: composer.take(into: text, for: id, folder: selectedSessionFolder), for: id), images: images)
    }

    /// Sends a failed `!` command to Claude with a question (ADR 0070). Other finished commands go along too, as
    /// they would with any message.
    func askAboutShell(_ id: UUID) async {
        guard shellCommands[id]?.isAttachable == true else { return }
        await sendTyped("This failed. Why?")
    }

    /// The folder a Session's `!` commands run in: its own, or the one chosen for a new Session.
    func shellFolder(_ id: SessionID) -> String? {
        selectedSession.flatMap { $0.sessionID == id ? $0.cwd : nil } ?? drafts[id]?.folder?.path ?? drafts.newSessions[id]?.path
    }

    /// The file being read to replace the shown transcript (`showMovedTranscript`).
    @ObservationIgnored var transcriptSwap: (file: URL, task: Task<Void, Never>)?

    /// What a Session's turns, goal and commands set off elsewhere. Before each start.
    private func follow(_ rt: SessionRuntime) {
        let id = rt.sessionID, driver = driver(of: id)
        rt.onResult = { [weak self] result in
            driver.turnEnded(id, result)
            if let self {
                // Before its pull requests are looked for: they're found by the branch (ADR 0217).
                if !has(.recordsBranch, id) { noteBranch(of: id) }
                if driver.connectors != nil { Task { if let place = self.connectorPlace(of: id) { await self.connectors.turnEnded(at: place) } } }
            }
            self?.pullRequests.turnEnded(id)
            self?.nestedWork.turnEnded(id, result)
            Task { await self?.nestedWork.settle() }
        }
        rt.onSettled = { [weak self] exited in
            if exited { self?.nestedWork.processEnded(id); self?.usage.stopWaiting(for: id) }
            Task { await self?.nestedWork.settle() }
            Task { await self?.goalWork.startWaiting(id) }
        }
        rt.onGoal = { [weak self] in self?.goalWork.changed($0, in: id) }
        rt.onState = { [weak self] in self?.goalWork.runClock(id, $0 == .running) }
        rt.onCommandStopped = { [weak self] in self?.commandNotes.note(command: $0, stopped: $1, in: id) }
        // Its harness tells the agent little (codex-facts), and nothing of a command the user stopped: it hears it with the next message, or
        // at once while it works towards a goal (ADR 0230).
        rt.onCommandEnded = { [weak self] command, end in
            self?.commandNotes.add([CommandNotes.line(command, end)], for: id)
            Task { await self?.goalWork.tellOfCommands(id) }
            // Its Session may have been all that kept a nested one waiting for a slot.
            Task { await self?.nestedWork.settle() }
        }
    }

    /// Remote Control lasts as long as the process: a restart (rewind, MCP change, back from the terminal, a crash) turns it back on.
    private func processStarted(_ rt: SessionRuntime) async {
        let id = rt.sessionID
        await remoteControl.processStarted(rt)
        guard driver(of: id).connectors != nil else { return }
        Task { [weak self] in
            guard let self, let place = connectorPlace(of: id) else { return }
            await connectors.processStarted(at: place)
        }
    }

    func transcriptExists(_ id: SessionID) -> Bool {
        if (try? store.session(id)) != nil { return true }
        guard let cwd = drafts.newSessions[id] else { return false }
        return FileManager.default.fileExists(atPath: transcriptURL(cwd: cwd, id: id).path)
    }

    /// The selected Session's folder, when known.
    var selectedSessionFolder: URL? { selectedSessionID.flatMap(cwd(of:)) }
    /// Sessions' folders as the index has them, read once: views ask on every render (the composer, the top bar, every
    /// prompt's file mentions as it's measured), and each ask was a database read. Cleared with each sidebar snapshot.
    @ObservationIgnored private var storedCwd: [SessionID: URL?] = [:]

    func cwd(of id: SessionID) -> URL? {
        if let c = drafts.newSessions[id] { return c }
        if let c = runtimes[id]?.cwd { return c }
        if let cached = storedCwd[id] { return cached }
        let c = (try? store.session(id)?.cwd).flatMap { $0 }.map { URL(fileURLWithPath: $0) }
        storedCwd[id] = .some(c)  // a Session the index has no folder for is remembered too
        return c
    }

    /// A process of ours runs it, headless or in a terminal.
    func isRunning(_ id: SessionID) -> Bool { runtimes[id]?.runner.isProcessRunning == true || terminals.isRunning(id) }

    /// Where the other Sessions with a process run, headless or in a terminal.
    private func foldersInUse(except id: SessionID) -> [URL] {
        let running = runtimes.filter { $0.value.runner.isProcessRunning }.map(\.key)
            + terminals.runners.filter { $0.value.isProcessRunning }.map(\.key)
        return running.filter { $0 != id }.compactMap(cwd(of:))
    }

    // MARK: Attention (principles.md, "Attention"; ADR 0016)

    /// A turn is still going (`AttentionStore.isTurnLive`), for the harnesses' drivers.
    func isTurnLive(_ id: SessionID) -> Bool { attention.isTurnLive(id) }

    /// Jumps to the next Session that needs you (⌘J), in sidebar order, wrapping around.
    func selectNextNeedsYou() {
        if let next = attention.nextNeedingYou { select(next) }
    }

    /// The user has seen the Session up to `offset` (the end, scrolled to the bottom while the window is key).
    func markSeen(_ id: SessionID, upTo offset: ByteOffset) {
        guard let current = selectedSession, current.id == id.rawValue, Int64(offset) > current.lastSeenOffset else { return }
        try? store.markSeen(id, upTo: offset)
    }

}

// MARK: Quitting

extension AppModel {
    /// Stops every running `claude` (the Runners' graceful shutdown: end of input, SIGTERM, then SIGKILL to
    /// the process group) before the app quits. Nothing to do when nothing was ever spawned.
    public func prepareToQuit() async {
        guard let services = _servicesIfCreated else { return }
        await connectors.stopHelpers()
        for id in runtimes.keys { commandNotes.processEnds(runtimes[id]) }
        async let terminals: Void = shells.closeAll()
        await services.pool.shutdownAll()
        await terminals
    }
}

// MARK: Context meter

extension AppModel {
    /// The selected Session's prompt-cache estimate (the status strip's Cache row).
    var selectedCacheWarmth: CacheWarmth? {
        guard let r = selectedSession else { return nil }
        return CacheWarmth.from(ttl: r.cacheTTL, lastResponse: r.lastResponseAt,
                                usage: r.lastUsageJSON.flatMap { try? JSONDecoder().decode(Usage.self, from: Data($0.utf8)) })
    }

    /// Whose plan the card shows: the selected Session's, else the one a new Session would use (ADR 0227).
    var planUsageKey: AccountKey {
        selectedSessionID.map { driver(of: $0).accountKey(of: $0) } ?? accounts.workspaceAccount(harnesses.lastPicked).key
    }

    /// The refresh button: asks the harness, without a model call and without saving a Session.
    func refreshPlanLimits() async {
        let key = planUsageKey
        do {
            try await usage.refresh(key) { try await harnesses.driver(key.harness).readPlanLimits(key, services: await readyServices()) }
        } catch {
            processStatus = "Couldn't read the plan limits: \((error as? HarnessRefusal)?.reason ?? "\(error)")"
        }
    }

    /// The selected Session's context use, from the index (what the transcript says fills it, else the last usage and
    /// the model) and the open transcript's compaction rows. Nil before the first reply.
    var contextUsage: ContextUsage? {
        guard let record = selectedSession else { return nil }
        let compactions = transcript?.rows.compactMap { row -> Int? in
            if case .compaction(_, _, let pre) = row { return pre } else { return nil }
        } ?? []
        if let tokens = record.contextTokens, let window = record.contextWindow {
            return ContextUsage(tokens: tokens, window: window, compactions: compactions)
        }
        guard let json = record.lastUsageJSON,
              let usage = try? JSONDecoder().decode(Usage.self, from: Data(json.utf8)) else { return nil }
        let tokens = ContextUsage.tokens(of: usage)
        let (window, assumed) = ContextWindows.window(for: record.model, learned: self.usage.contextWindows, tokens: tokens)
        return ContextUsage(tokens: tokens, window: window, windowIsAssumed: assumed,
                            compactions: compactions)
    }
}

// MARK: Changes (the side pane's Changes tab, ADRs 0145, 0196)

extension AppModel {
    /// Whether the side pane shows the Session's changes.
    var showsChanges: Bool { changesPanelOpen && changedFiles.mode == .session }

    /// Opens the Changes tab on the Session's changed files, and `path` (absolute, as the transcript names it) with
    /// its first change in view if given. Read-only.
    func showChanges(focus path: String? = nil) {
        toggles.sidePane.show(.changes)
        changedFiles.mode = .session
        if let path { changedFiles.openChange(ReviewText.relative(path, to: selectedSessionFolder)) }
        Task { await loadChanges() }
    }

    /// Opens the file of the diff shown in Changes as it is, in Files, with the lines in view in the middle.
    func openChangedFile() {
        guard let path = changedFiles.selected?.path else { return }
        showFile(path, line: changedFiles.middleLine)
    }

    /// Reads the changes off the main actor.
    func loadChanges() async {
        // `selectedSession` arrives a moment after a switch: until then it's still the last Session's record.
        guard let id = selectedSessionID, let url = selectedSession.flatMap({ $0.id == id.rawValue ? $0.url : nil }) ?? transcript?.fileURL
        else { changes = []; return }
        let found = await Task.detached(priority: .userInitiated) {
            (try? FileChanges.read(TranscriptFileReader(fileURL: url))) ?? []
        }.value
        guard selectedSessionID == id, found != changes else { return }
        changes = found
    }

    /// Files and lines the selected Session changed, for the header's count (nil until loaded).
    var changeTotals: (files: Int, added: Int, removed: Int)? {
        changes.map { c in (c.count, c.reduce(0) { $0 + $1.added }, c.reduce(0) { $0 + $1.removed }) }
    }
}

// MARK: Sections

extension AppModel {
    /// The Section holding the selected Session (nil for Unsorted or a new Session).
    var selectedSection: SidebarSnapshot.Section? {
        guard let selected = selectedSessionID else { return nil }
        // A fork that hasn't started yet sits in its parent's Section (ADR 0039).
        let id = pendingForks[selected]?.from ?? selected
        return workspaces.sidebar.sections.first { $0.sessions.contains { $0.sessionID == id } }
    }
}

// MARK: Prompt history (M2 step 28)

extension AppModel {
    /// The project prompt history filters to: the selected Session's Section repo, else its cwd.
    var historyProject: String? { selectedSection?.record.repoPath ?? selectedSession?.cwd }

    /// History rows: recent prompts for an empty query, else FTS5 matches. The full prompt rides in
    /// `keywords` (Tab inserts it); the id is the Session to jump to.
    func historyEntries(_ query: String, allProjects: Bool) -> [PickerEntry] {
        let prefix = allProjects ? nil : historyProject
        let q = query.trimmingCharacters(in: .whitespaces)
        let hits = (try? q.isEmpty ? store.recentPrompts(limit: 60, cwdPrefix: prefix)
                                   : store.searchPrompts(q, limit: 60, cwdPrefix: prefix)) ?? []
        return hits.enumerated().map { i, hit in
            let firstLine = hit.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? hit.text
            let project = hit.cwd.map { URL(fileURLWithPath: $0).lastPathComponent }
            return PickerEntry(id: "\(hit.sessionId)#\(i)", title: String(firstLine.prefix(160)),
                               detail: [allProjects ? project : nil, hit.timestamp.map { RelativeTime.short($0) }].compactMap { $0 }.joined(separator: " · "),
                               keywords: hit.text)
        }
    }
}

// MARK: Native built-ins (M2 step 32)

extension AppModel {
    /// `/context`: the harness's own breakdown. Starts the Session's process if needed.
    func showContextReport() async {
        guard let id = selectedSessionID else { return }
        guard let part = driver(of: id).contextReport else { processStatus = "Couldn't read the context: not available for \(agentName(id)) yet."; return }
        do {
            usage.report = .context(try await part.contextReport(from: try await processes.start(id)))
        } catch {
            processStatus = "Couldn't read the context: \((error as? HarnessRefusal)?.reason ?? "\(error)")"
        }
    }

    /// `/usage`: sent headless; the CLI answers with a synthetic message (no API call), shown natively.
    func showUsageReport() async {
        guard let id = selectedSessionID else { return }
        usage.ask(id, of: driver(of: id).accountKey(of: id))
        if await !send("/usage") { usage.stopWaiting(for: id) }
    }
}
