import AppCore
import Foundation
import ReadModel
import Runners
import SessionIndex

/// What the app knows about a Codex Session it opened or started, beside its row in the index (ADR 0213).
struct CodexSession {
    /// The rollout file; nil before the first prompt of a new Session.
    var file: URL?
    /// Codex's ID for it; nil until Codex has picked one.
    var threadID: String?
    /// A fork that hasn't started: the last of its parent's turns it keeps. Nil: all of them, a running one as far as it is.
    var forkTurn: String?
}

/// What only Codex needs from the app.
@MainActor
protocol CodexHost: HarnessHost {
    /// Remembers which of Codex's threads the Session is.
    func noteThread(_ thread: String, of id: SessionID) throws
    /// The Session's transcript goes on in this file: a new one's, or the one a rewind made.
    func transcriptMoved(to file: URL, of id: SessionID) async
    /// Codex finished an item. A new Session's file appears with its first one.
    func transcriptWritten(_ id: SessionID)
    func noteBranch(of id: SessionID)
}

extension AppModel: CodexHost {}

/// What was picked for a Codex Session (ADR 0214).
struct CodexPicks: Codable, Equatable {
    var mode: SessionMode?
    var model: String?
    var effort: String?
}

/// Codex's side of what differs between harnesses (ADR 0222): the same controls as Claude's with Codex's own values, sent with
/// every turn, so a pick applies from the next one (ADR 0214).
@MainActor @Observable
final class CodexDriver: HarnessDriver {
    let features: HarnessFeatures = []

    @ObservationIgnored unowned var host: (any CodexHost)!
    /// Tests run Sessions on an in-memory process instead of the CLI.
    @ObservationIgnored var launcher: (any CodexLaunching)?
    @ObservationIgnored private let defaults: UserDefaults
    /// Codex's own folder; nil when the app has none.
    @ObservationIgnored private let home: URL?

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
    /// Codex's models, as it last listed them.
    private(set) var catalog: CodexCatalog?

    init(defaults: UserDefaults, home: URL?, threads: [String: SessionID]) {
        (self.defaults, self.home, self.threads) = (defaults, home, threads)
        let all = defaults.data(forKey: "codexPicks").flatMap { try? JSONDecoder().decode([String: CodexPicks].self, from: $0) } ?? [:]
        picks = Dictionary(uniqueKeysWithValues: all.map { (SessionID($0.key), $0.value) })
        catalog = defaults.data(forKey: "codexCatalog").flatMap { try? JSONDecoder().decode(CodexCatalog.self, from: $0) }
    }

    // MARK: New Sessions

    func begin(_ id: SessionID) { if picks[id] == nil { picks[id] = lastPicks } }

    func commit(_ draft: NewSessionDraft, of id: SessionID) {}

    func inherit(from parent: SessionID, to id: SessionID, as use: HarnessInheritance) {
        let settings = turnSettings(parent)
        picks[id] = switch use {
        // The mode is the last one picked, so never the parent's Bypass (ADR 0175).
        case .fork: CodexPicks(mode: lastPicks.mode, model: settings.model, effort: settings.effort)
        case .sideChat: CodexPicks(mode: currentMode(parent), model: settings.model, effort: settings.effort)
        case .nested(let model, let effort, let mode):
            CodexPicks(mode: mode ?? currentMode(parent), model: model ?? modelToSend(parent), effort: effort ?? self.effort(of: parent)?.id)
        }
    }

    // MARK: Its file and thread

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

    // MARK: Running

    func checkInstalled(_ services: RunnerServices) throws { _ = try launcher(services) }

    private func launcher(_ services: RunnerServices) throws -> any CodexLaunching {
        if let launcher { return launcher }
        guard let executable = CLIExecutable.locate("codex", environment: services.environment.values) else {
            throw CodexError(method: "PATH", message: "`codex` isn't installed or isn't on the PATH")
        }
        return SupervisedCodexLauncher(supervisor: services.supervisor, executable: executable, environment: services.environment.values)
    }

    func prepareStart(of id: SessionID, services: RunnerServices) throws -> HarnessStart {
        // Not opened since the app started: only the index knows its thread.
        if sessions[id] == nil, let record = host.record(of: id) { note(record) }
        let runner = try host.runtimes[id]?.runner as? CodexRunner
            ?? CodexRunner(launcher: launcher(services), lock: services.locks, threadID: sessions[id]?.threadID)
        runner.turnSettings = { [weak self] in self?.turnSettings(id) ?? CodexTurnSettings() }
        runner.appTools = { [weak host] in host?.appTools(for: id) ?? AppToolRegistry(servers: []) }
        return HarnessStart(runner: runner, launch: try launch(id))
    }

    private func launch(_ id: SessionID) throws -> SessionLaunch {
        if sessions[id]?.threadID != nil { return host.pendingRewinds[id].map { .rewind(id, at: $0.anchor) } ?? .resume(id) }
        guard let parent = host.pendingForks[id]?.from else { return .new(id) }
        guard let thread = sessions[parent]?.threadID ?? host.record(of: parent)?.threadId else {
            throw CodexError(method: "thread/fork", message: "the Session it's a fork of is unknown")
        }
        return .fork(id, from: SessionID(thread), at: sessions[id]?.forkTurn)
    }

    func connect(_ runtime: SessionRuntime, of id: SessionID) {
        runtime.onTranscriptWritten = { [weak host] in host?.transcriptWritten(id) }
    }

    func started(_ runtime: SessionRuntime, of id: SessionID) async throws {
        guard let runner = runtime.runner as? CodexRunner else { return }
        if let thread = runner.threadID, thread != sessions[id]?.threadID {
            // Before the file appears, so the index files it under this Session.
            try host.noteThread(thread, of: id)
            threads[thread] = id
            sessions[id, default: CodexSession()].threadID = thread
        }
        if let file = runner.transcript {
            sessions[id, default: CodexSession()].file = file
            await host.transcriptMoved(to: file, of: id)
        }
        Task { [weak self] in
            guard let catalog = try? await runner.catalog() else { return }
            self?.store(catalog)
        }
    }

    /// Before its pull requests are looked for: they're found by the branch (ADR 0217).
    func turnEnded(_ id: SessionID, _ result: TurnResult) { host.noteBranch(of: id) }

    func rename(_ id: SessionID, to title: String) async { try? await (host.runtimes[id]?.runner as? CodexRunner)?.rename(title) }

    // MARK: What an agent may pick for a child

    func childMode(named name: String) -> SessionMode? { SessionMode(rawValue: name) }
    func childName(of mode: SessionMode) -> String { mode.rawValue }
    /// Codex isn't offered a model for a child (ADR 0216).
    func childModel(_ asked: String, of parent: SessionID) -> String? { nil }

    /// One its model takes, at or below the Session's own.
    func childEffort(_ asked: String, of parent: SessionID) -> String? {
        let offered = catalog?.model(model(of: parent))?.efforts.map(\.id) ?? []
        guard let own = effort(of: parent).flatMap({ offered.firstIndex(of: $0.id) }), let index = offered.firstIndex(of: asked) else { return nil }
        return index <= own ? asked : nil
    }

    var childModels: [ModelChoice] { (catalog?.models ?? []).map { ModelChoice(id: $0.id, name: $0.name, isCurrent: false) } }

    func efforts(ofModel model: String?, for id: SessionID) -> [EffortChoice] {
        (catalog?.model(model ?? self.model(of: id))?.efforts ?? []).map(EffortChoice.init(codex:))
    }

    func displayName(ofModel model: String) -> String { model }

    // MARK: Mode

    /// Its Runner says what each one means.
    let modes: [SessionMode] = [.manual, .auto, .bypass]
    let hasLongModeSummaries = true

    /// Codex edits inside the folder without asking, also in Manual, unlike Claude: the line must say so (ADR 0213).
    func summary(of mode: SessionMode) -> String {
        switch mode {
        case .auto: "Edits files here and in temp folders without asking; Codex’s own reviewer decides on the rest"
        case .bypass: "Never asks, and has no sandbox — use with care"
        case .manual, .acceptEdits, .plan: "Edits files here and in temp folders without asking; asks you about the rest"
        }
    }

    func mode(of id: SessionID) -> SessionMode? { currentMode(id) }

    /// Its own pick, else the last one for Codex. Never read from the file: a Bypass set elsewhere must not carry over here.
    private func currentMode(_ id: SessionID) -> SessionMode { picks[id]?.mode ?? lastPicks.mode ?? .manual }

    func pickMode(_ mode: SessionMode, for id: SessionID) async { pick(for: id) { $0.mode = mode } }

    // MARK: Model and effort

    func modelMenu(_ id: SessionID) -> ModelMenuContent {
        let current = model(of: id)
        let models = (catalog?.models ?? []).map { ModelChoice(id: $0.id, name: $0.name, isCurrent: $0.id == current) }
        return ModelMenuContent(main: Array(models.prefix(3)), more: Array(models.dropFirst(3)),
                                efforts: efforts(ofModel: current, for: id), effort: effort(of: id))
    }

    /// Before Codex has run here, the list is the copy Codex keeps itself. Starts nothing.
    func prepareMenu() async {
        guard catalog == nil, let home else { return }
        let cached = await Task.detached(priority: .userInitiated) { CodexCatalog.cached(in: home) }.value
        if catalog == nil { catalog = cached }
    }

    /// Never "Default" (ADR 0175).
    func modelName(of id: SessionID) -> String {
        let model = model(of: id)
        return catalog?.model(model)?.name ?? model ?? "Model"
    }

    func pickedModel(_ id: SessionID) -> String? { picks[id]?.model }
    func pickModel(_ model: String, for id: SessionID) async { pick(for: id) { $0.model = model } }

    /// The effort, among those its model takes. Nil: not known.
    func effort(of id: SessionID) -> EffortChoice? {
        let wanted = picks[id]?.effort ?? record(id)?.effort ?? catalog?.configEffort
        guard let model = catalog?.model(model(of: id)), !model.efforts.isEmpty else {
            return wanted.map { EffortChoice(codex: .init(id: $0, summary: "")) }
        }
        return (model.efforts.first { $0.id == wanted } ?? model.efforts.first { $0.id == model.defaultEffort }).map(EffortChoice.init(codex:))
    }

    func pickEffort(_ effort: EffortChoice, for id: SessionID) async { pick(for: id) { $0.effort = effort.id } }

    /// The one picked here, else the one its last turn ran with. Nil: Codex's config decides.
    private func modelToSend(_ id: SessionID) -> String? { picks[id]?.model ?? record(id)?.model }

    /// The model it runs with, as far as it's known.
    private func model(of id: SessionID) -> String? { modelToSend(id) ?? catalog?.configModel }

    private func record(_ id: SessionID) -> SessionRecord? { host.drafts[id] == nil ? host.record(of: id) : nil }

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
        return CodexTurnSettings(mode: mode, model: model, effort: effort)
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

    func store(_ new: CodexCatalog) {
        guard new != catalog, !new.models.isEmpty else { return }
        catalog = new
        defaults.set(try? JSONEncoder().encode(new), forKey: "codexCatalog")
    }
}
