import AppCore
import Foundation
import Git
import Observation
import ReadModel
import Runners
import SessionIndex

/// The nested Sessions the app knows of (ADR 0205): every card and child with its state, the cards a call waits on, and
/// what the parents' Claude hasn't been told yet. Kept in the index database; the JSONL has none of it.
@MainActor @Observable
final class NestedSessionsModel {
    enum OfferAnswer: Sendable { case newSession, here, nobody }

    private let store: SessionIndexStore
    private(set) var records: [String: NestedSessionRecord] = [:]
    /// `tool_use` ID → record ID: the card's call, and the call that started it.
    private var byToolUse: [String: String] = [:]
    /// Child → parent, for the sidebar.
    private(set) var parents: [String: String] = [:]
    /// Offers whose call is still open. The row draws the offer card only for these.
    private(set) var openOffers: Set<String> = []
    @ObservationIgnored private var waiting: [String: CheckedContinuation<OfferAnswer, Never>] = [:]
    @ObservationIgnored private(set) var notes: [NestedNoteRecord] = []

    /// Children running a turn the app gave them: only its end may wake the parent.
    @ObservationIgnored var briefed: Set<SessionID> = []
    /// Suggestions made in the running turn, by parent.
    @ObservationIgnored var suggestions: [SessionID: Int] = [:]
    /// Turns in a row that only notes started, by parent.
    @ObservationIgnored var noteTurns: [SessionID: Int] = [:]
    @ObservationIgnored var delivering: Set<SessionID> = []
    @ObservationIgnored var starting: Set<String> = []
    /// Children whose process is starting: not in `parents` yet, but already no parents themselves.
    @ObservationIgnored var startingChildren: Set<SessionID> = []
    /// After this many note turns without a word from the user, notes wait for them.
    static let noteTurnLimit = 5
    static let suggestionLife: TimeInterval = 7 * 24 * 3600

    init(store: SessionIndexStore, now: Date = Date()) {
        self.store = store
        notes = (try? store.nestedNotes()) ?? []
        for var r in (try? store.nestedSessions()) ?? [] {
            let before = r
            switch r.state {
            // Its process ended with the last run of the app, and nothing starts by itself at launch: a card again.
            case .waiting: r.state = .open
            case .open where r.prompt == nil, .accepted: r.state = .expired
            case .open where now.timeIntervalSince(r.createdAt) > Self.suggestionLife: r.state = .expired
            default: break
            }
            if r != before { try? store.save(r) }
            index(r)
        }
    }

    private func index(_ r: NestedSessionRecord) {
        if let old = records[r.id], let child = old.childId, old.state == .started { parents[child] = nil }  // set again below
        records[r.id] = r
        for id in [r.toolUseId, r.startToolUseId].compactMap({ $0 }) { byToolUse[id] = r.id }
        if let child = r.childId, r.state == .started { parents[child] = r.parentId }
    }

    func save(_ r: NestedSessionRecord) {
        guard records[r.id] != r else { return }
        index(r)
        try? store.save(r)
    }

    @discardableResult
    func update(_ id: String, _ change: (inout NestedSessionRecord) -> Void) -> NestedSessionRecord? {
        guard var r = records[id] else { return nil }
        change(&r)
        save(r)
        return r
    }

    func record(toolUse id: String?) -> NestedSessionRecord? { id.flatMap { byToolUse[$0] }.flatMap { records[$0] } }

    func record(child: SessionID) -> NestedSessionRecord? {
        guard parents[child.rawValue] != nil else { return nil }
        return records.values.first { $0.childId == child.rawValue && $0.state == .started }
    }

    func children(of parent: SessionID) -> [NestedSessionRecord] {
        records.values.filter { $0.parentId == parent.rawValue && $0.state == .started }.sorted { $0.createdAt < $1.createdAt }
    }

    // MARK: Offers

    /// The offer a Session's call waits on.
    func openOffer(of parent: SessionID) -> NestedSessionRecord? {
        guard !openOffers.isEmpty else { return nil }
        return openOffers.compactMap { records[$0] }.first { $0.parentId == parent.rawValue }
    }

    /// Waits for the card's answer; `nobody` when the call is cancelled (the turn was stopped, the process ended).
    func answer(to id: String) async -> OfferAnswer {
        openOffers.insert(id)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                if Task.isCancelled { openOffers.remove(id); c.resume(returning: .nobody) } else { waiting[id] = c }
            }
        } onCancel: {
            Task { @MainActor in self.resolve(id, .nobody) }
        }
    }

    func resolve(_ id: String, _ answer: OfferAnswer) {
        openOffers.remove(id)
        waiting.removeValue(forKey: id)?.resume(returning: answer)
    }

    // MARK: Notes

    @discardableResult
    func add(_ note: NestedNoteRecord) -> NestedNoteRecord? {
        guard let saved = try? store.add(note) else { return nil }
        notes.append(saved)
        return saved
    }

    func notes(for parent: SessionID) -> [NestedNoteRecord] { notes.filter { $0.parentId == parent.rawValue } }

    func remove(_ delivered: [NestedNoteRecord]) {
        let ids = delivered.compactMap(\.id)
        guard !ids.isEmpty else { return }
        try? store.removeNestedNotes(ids)
        notes.removeAll { $0.id.map(ids.contains) == true }
    }
}

/// What an offer does (ADR 0210): the card's "Don't ask again" and Settings change it.
enum NestedOfferPolicy: String, CaseIterable, Identifiable {
    case ask, newSession, here

    static let key = "nestedOfferPolicy"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ask: "Ask each time"
        case .newSession: "Always start a new Session"
        case .here: "Always do it here"
        }
    }
}

/// What a card's Options change.
struct NestedOptions: Equatable {
    var worktree: Bool
    var model: String?
    var effort: String?
    var mode: SessionMode?
}

/// A child's approval or question, shown in its parent.
struct NestedRequest {
    let child: SessionID
    let title: String
    let runtime: SessionRuntime
    let request: ToolPermissionRequest
}

/// A child as its row in the parent shows it.
struct NestedStatus: Equatable {
    var state: AttentionState
    var line: String
    var needsInput = false
}

// MARK: - The tools (ADR 0205)

extension AppModel {
    /// The Settings switch for `start_session` (on unless turned off).
    static let nestedSessionsKey = "nestedSessions"

    var nestedOfferPolicy: NestedOfferPolicy {
        defaults.string(forKey: NestedOfferPolicy.key).flatMap(NestedOfferPolicy.init) ?? .ask
    }

    /// The nested Session tools for a Session: none in a side chat, nor in a nested Session (one level).
    func nestedTools(for id: SessionID) -> NestedSessionTools? {
        guard defaults.object(forKey: Self.nestedSessionsKey) as? Bool ?? true,
              sideChatParents[id] == nil, nested.parents[id.rawValue] == nil, !nested.startingChildren.contains(id) else { return nil }
        return NestedSessionTools(harness: harness(of: id),
                                  start: { [weak self] in await self?.startSessionCall(id, $0) ?? ("The app is closing.", true) },
                                  dismiss: { [weak self] in await self?.dismissTaskCall(id, $0) ?? ("The app is closing.", true) },
                                  message: { [weak self] in await self?.messageSessionCall(id, $0) ?? ("The app is closing.", true) },
                                  handOff: { [weak self] in await self?.handOffCall(id, $0) ?? ("The app is closing.", true) })
    }

    func startSessionCall(_ parent: SessionID, _ call: AppToolCall) async -> (text: String, isError: Bool) {
        let args = call.arguments
        func text(_ key: String) -> String? {
            let t = args[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return t.isEmpty ? nil : t
        }
        let codex = harness(of: parent) == .codex
        let fork = args["context"]?.stringValue == "fork"
        let prompt = text("prompt"), background = fork ? nil : text("background")
        func briefProblem(_ prompt: String?, _ background: String?) -> String? {
            if prompt == nil { return "Not started: prompt is missing. Write the task, the files or area, and what done looks like." }
            if !fork, (background?.count ?? 0) < NestedSessionTools.shortestBackground {
                return "Not started: background needs at least \(NestedSessionTools.shortestBackground) characters. The new session sees nothing of this conversation."
            }
            return nil
        }

        if let proposal = text("proposal_id") {
            guard let r = nested.records[proposal], r.parentId == parent.rawValue else {
                return ("Not started: there is no proposal \(proposal) in this session.", true)
            }
            switch r.state {
            case .accepted:
                if let problem = briefProblem(prompt, background) { return (problem, true) }
                nested.update(r.id) { $0.prompt = prompt; $0.background = background; $0.fork = fork; $0.startToolUseId = call.toolUseID }
            case .open where r.prompt != nil:
                nested.update(r.id) { $0.startToolUseId = call.toolUseID }
            case .started: return ("It is already running: \(Self.link(r)).", false)
            case .waiting: return ("It is already waiting to start.", false)
            case .open: return ("Not started: the user hasn't answered the card yet.", true)
            case .here: return ("Not started: the user wants it done here.", true)
            case .dismissed: return ("Not started: the user dismissed this suggestion. Don't start it unless they ask again.", true)
            case .withdrawn, .expired: return ("Not started: this proposal is over. Start it anew if the user still wants it.", true)
            }
            return await startResult(r.id)
        }

        guard let title = text("title").map({ String($0.prefix(60)) }) else { return ("Not started: title is missing.", true) }
        let kind: NestedSessionRecord.Kind
        switch args["initiation"]?.stringValue {
        case "user_asked": kind = .asked
        case "offer": kind = .offer
        case "own_initiative": kind = .suggestion
        default: return ("Not started: initiation must be user_asked, offer or own_initiative.", true)
        }
        if kind != .offer, let problem = briefProblem(prompt, background) { return (problem, true) }
        if kind == .suggestion, nested.suggestions[parent, default: 0] >= NestedSessionTools.suggestionsPerTurn {
            return ("Not shown: this turn already has \(NestedSessionTools.suggestionsPerTurn) suggestions. Name this one in your reply instead.", true)
        }
        var record = NestedSessionRecord(
            id: "task_" + UUID().uuidString.prefix(8).lowercased(), parentId: parent.rawValue, toolUseId: call.toolUseID,
            kind: kind, title: title, name: Self.handle(text("name") ?? title), prompt: kind == .offer ? nil : prompt,
            background: kind == .offer ? nil : background, worktree: args["use_worktree"]?.boolValue ?? false, createdAt: Date())
        record.fork = fork && kind != .offer
        if let asked = text("permission_mode").flatMap(codex ? { SessionMode(rawValue: $0) } : SessionMode.init(cli:)), modes(for: parent).contains(asked) {
            if let own = currentMode(parent), asked.freedom > own.freedom {
                return ("Not started: \(codex ? asked.rawValue : asked.cli) is looser than this session's \(codex ? own.rawValue : own.cli). Leave permission_mode out to inherit it.", true)
            }
            record.mode = asked.rawValue
        }
        if codex, !record.fork {
            if let effort = text("effort"), codexEffort(effort, isWithin: parent) { record.effort = effort }
        }
        // Another model would have to read the whole conversation anew.
        if !codex, !record.fork, let model = text("model"), Self.modelRank(model) <= Self.modelRank(nestedModel(of: parent)) { record.model = model }
        if !codex, !record.fork, let effort = text("effort").flatMap(EffortLevel.init), let own = currentEffort(parent), effort.rank <= own.rank {
            record.effort = effort.rawValue
        }
        nested.save(record)

        switch kind {
        case .asked, .handOff:  // a hand-off has a call of its own
            return await startResult(record.id)
        case .suggestion:
            nested.suggestions[parent, default: 0] += 1
            return ("""
                Suggested; nothing runs yet. task_id: \(record.id). The user sees a card and may start it, have it done here, \
                or dismiss it; a note tells you which. Don't wait for it and don't repeat the card's text. If they tell you to \
                start it, call start_session with proposal_id "\(record.id)" alone.
                """, false)
        case .offer:
            // Read per call, so a change in Settings counts from the next offer on.
            switch nestedOfferPolicy {
            case .ask: break
            case .newSession:
                nested.update(record.id) { $0.state = .accepted }
                return ("""
                    No card was shown: the user chose to always start a new session for these. It hasn't started: call \
                    start_session again now with proposal_id "\(record.id)", prompt and background.
                    """, false)
            case .here:
                nested.update(record.id) { $0.state = .here }
                return ("""
                    No card was shown: the user chose to always do these here. Do the task in this session now. They can \
                    change this in the app's Settings; say so only if they expected a session of its own.
                    """, false)
            }
            switch await nested.answer(to: record.id) {
            case .newSession:
                nested.update(record.id) { $0.state = .accepted }
                return ("""
                    The user chose New session. It hasn't started: call start_session again now with proposal_id \
                    "\(record.id)", prompt and background.
                    """, false)
            case .here:
                nested.update(record.id) { $0.state = .here }
                return ("The user chose Do it here. Do the task in this session now.", false)
            case .nobody:
                nested.update(record.id) { $0.state = .expired }
                return ("Nobody answered the card, so nothing started.", true)
            }
        }
    }

    /// The task Claude is in the middle of goes on in a fork of this conversation, so it can answer the user here (ADR 0211).
    func handOffCall(_ parent: SessionID, _ call: AppToolCall) async -> (text: String, isError: Bool) {
        func text(_ key: String) -> String? {
            let t = call.arguments[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return t.isEmpty ? nil : t
        }
        guard let title = text("title").map({ String($0.prefix(60)) }) else { return ("Not moved: title is missing.", true) }
        guard let plan = text("remaining_plan") else {
            return ("Not moved: remaining_plan is missing. Write what is left to do, the files, and what done looks like.", true)
        }
        var record = NestedSessionRecord(
            id: "task_" + UUID().uuidString.prefix(8).lowercased(), parentId: parent.rawValue, toolUseId: call.toolUseID,
            kind: .handOff, title: title, name: Self.handle(title), prompt: plan, createdAt: Date())
        record.fork = true
        nested.save(record)
        await startNested(record.id, duringItsCall: true)
        guard let r = nested.records[record.id] else { return ("Not moved.", true) }
        switch r.state {
        case .started:
            return ("""
                Moved: \(Self.link(r)), name \(r.name), goes on with the task, \(nestedPlace(r)). Stop that task here and leave \
                its files alone. Answer the user's new message now, without a recap. A note brings you its report when its turn ends.
                """, false)
        case .waiting:
            return ("""
                Moved, but not running yet: \(services.pool.policy.maxRunning) sessions are busy. "\(r.title)" goes on by itself \
                when one of them is done. Stop that task here and leave its files alone. Answer the user's new message now.
                """, false)
        default:
            // No card: Claude goes on with the task here, so nobody should start it a second time.
            nested.update(r.id) { $0.state = .expired }
            return ("""
                Not moved: \(r.problem ?? "unknown problem"). The task is still yours: answer the user's new message, then go \
                on with it here.
                """, true)
        }
    }

    func dismissTaskCall(_ parent: SessionID, _ call: AppToolCall) async -> (text: String, isError: Bool) {
        let id = call.arguments["task_id"]?.stringValue ?? ""
        guard let r = nested.records[id], r.parentId == parent.rawValue else { return ("Not withdrawn: there is no task \(id) in this session.", true) }
        switch r.state {
        case .open where !nested.starting.contains(id):
            nested.update(id) { $0.state = .withdrawn }
            return ("Withdrawn: the card is gone.", false)
        case .started: return ("Not withdrawn: the user started it: \(Self.link(r)). Don't do it here.", false)
        case .open, .waiting, .accepted: return ("Not withdrawn: it is being started. Don't do it here.", false)
        case .here: return ("Not withdrawn: the user asked you to do it here.", false)
        case .dismissed, .withdrawn, .expired: return ("The card was already gone.", false)
        }
    }

    /// A follow-up to a child (ADR 0206). Kept as a note for the child until it can take it.
    func messageSessionCall(_ parent: SessionID, _ call: AppToolCall) async -> (text: String, isError: Bool) {
        let message = call.arguments["message"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !message.isEmpty else { return ("Not sent: message is missing.", true) }
        let children = nested.children(of: parent)
        var key = call.arguments["session"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let link = key.range(of: "#session-") { key = String(key[link.upperBound...].prefix { $0 != ")" }) }
        let named = children.filter { $0.childId == key }.isEmpty ? children.filter { $0.name == key } : children.filter { $0.childId == key }
        guard let r = named.first, let child = r.child else {
            return ("Not sent: you started no session \"\(key)\" here. \(nestedList(parent))", true)
        }
        guard named.count == 1 else { return ("Not sent: several sessions are named \(key). Use the id. \(nestedList(parent))", true) }
        let note = nested.add(NestedNoteRecord(parentId: child.rawValue, title: title(of: parent), text: message, wakes: true))
        guard let note else { return ("Not sent: the app couldn't store the message.", true) }
        let problem = await deliverMessages(to: child)
        if let problem { return ("Not sent: \(problem)", true) }
        if nested.notes.contains(where: { $0.id == note.id }) {
            return ("Queued: \(Self.link(r)) gets it when it can take a turn (it is busy, or every slot is). Don't send it again. A note brings you its report.", false)
        }
        return ("Sent: \(Self.link(r)) is working on it. A note brings you its report when its turn ends.", false)
    }

    private func startResult(_ id: String) async -> (text: String, isError: Bool) {
        await startNested(id, duringItsCall: true)
        guard let r = nested.records[id] else { return ("Not started.", true) }
        switch r.state {
        case .started:
            return ("""
                Started: \(Self.link(r)), name \(r.name), \(nestedPlace(r)). A note brings you its report when its turn ends. \
                Don't poll for it and don't guess its result.
                """, false)
        case .waiting:
            return ("""
                Not running yet: \(services.pool.policy.maxRunning) sessions are busy. "\(r.title)" starts by itself when one \
                of them is done. Don't start it again.
                """, false)
        default:
            return ("""
                Couldn't start it: \(r.problem ?? "unknown problem"). The card stays, so the user can change its options and \
                start it. Tell them; don't try again unless they ask.
                """, true)
        }
    }

    // MARK: Starting

    /// Starts a card's Session, or leaves it waiting when every slot is busy. A failure goes on the card.
    /// `duringItsCall`: Claude's call for it is still open, so the parent's conversation ends there.
    func startNested(_ id: String, duringItsCall: Bool = false) async {
        guard let r = nested.records[id], r.state == .open || r.state == .accepted || r.state == .waiting,
              let prompt = r.prompt, nested.starting.insert(id).inserted else { return }
        defer { nested.starting.remove(id) }
        let child = r.child ?? SessionLaunch.newSession().sessionID
        let services = await readyServices()
        guard services.pool.hasRoom(for: child) else {
            nested.update(id) { $0.state = .waiting; $0.problem = nil }
            return
        }
        do {
            try await prepareNested(r, as: child)
            if r.fork { await setForkPoint(r, of: child, duringItsCall: duringItsCall) }
            let brief = NestedBrief(background: r.background ?? "", task: prompt).text
            startingPrompts[child] = StartingPrompt(text: brief, images: [])
            nested.startingChildren.insert(child)
            defer { startingPrompts[child] = nil; nested.startingChildren.remove(child) }
            let rt = try await runtimeToSend(child)
            // Before the prompt goes out: from here on its turn may end.
            nested.briefed.insert(child)
            nested.update(id) { $0.state = .started; $0.childId = child.rawValue; $0.problem = nil }
            await rt.send(NestedSessions.reminder(childRules(r, child)) + brief, shownAs: brief, promptRows: 0)
            if let failure = rt.failure { throw NestedStartError(description: failure) }
        } catch RunnerPoolError.atCapacity {
            nested.update(id) { $0.state = .waiting; $0.childId = child.rawValue; $0.problem = nil }
        } catch {
            nested.briefed.remove(child)
            nested.update(id) { $0.state = .open; $0.childId = nil; $0.problem = "\(error)" }
        }
    }

    private func setForkPoint(_ r: NestedSessionRecord, of child: SessionID, duringItsCall: Bool) async {
        guard isCodex(child) else {
            pendingForks[child] = (r.parent, duringItsCall ? nil : await handOffPoint(r))
            return
        }
        // Codex forks between turns: a moved task that waited keeps the turn that moved it. While that turn runs, Codex takes
        // the conversation as it is (ADR 0219).
        var turn: CodexTurns.Turn?
        if !duringItsCall, r.kind != .suggestion, let call = r.startToolUseId ?? r.toolUseId, let file = transcriptURL(of: r.parent) {
            turn = await Task.detached { try? TranscriptFileReader(fileURL: file).codexTurns().turn(ofLine: call)?.turn }.value
        }
        if turn?.hasEnded != true { turn = nil }
        codexSessions[child]?.forkTurn = turn?.id
        pendingForks[child] = (r.parent, turn?.lastLine)
    }

    /// Where a moved task that had to wait is cut from its parent: at the call that moved it. What the parent talked about
    /// since isn't the task's. Nil (a suggestion, or the line isn't found): the whole conversation.
    private func handOffPoint(_ r: NestedSessionRecord) async -> String? {
        guard r.kind != .suggestion, let call = r.startToolUseId ?? r.toolUseId, let file = transcriptURL(of: r.parent) else { return nil }
        return await Task.detached { NestedSessions.uuid(ofCall: call, in: file) }.value
    }

    /// The child's folder, Section, name and controls, all before its first prompt. A retry keeps what was made.
    private func prepareNested(_ r: NestedSessionRecord, as child: SessionID) async throws {
        guard newSessions[child] == nil else { return }
        let parent = r.parent
        guard let folder = cwd(of: parent) else { throw NestedStartError(description: "the session's folder is unknown") }
        if r.worktree {
            guard let repo = GitRepo.find(containing: folder) else {
                throw NestedStartError(description: "\(folder.lastPathComponent) isn't a git repository, so it can't have a worktree")
            }
            var draft = NewSessionDraft(folder: folder, repo: repo)
            draft.worktree = true
            draft.task = r.title
            drafts[child] = draft
            defer { drafts[child] = nil }
            try await checkOutDraft(child)
            newSessions[child] = drafts[child]?.worktreePath ?? folder
        } else {
            newSessions[child] = folder
        }
        sessionAccounts[child] = account(of: parent).id
        if let section = (try? store.assignment(of: parent)) ?? nil { moveSession(child, toSection: section.sectionId) }
        try? store.renameSession(child, to: r.title)
        // Its parent's harness, and nothing of this counts as the last pick (ADR 0216).
        if harness(of: parent) == .codex {
            codexSessions[child] = CodexSession()
            codexPicks[child] = CodexPicks(mode: r.mode.flatMap(SessionMode.init(rawValue:)) ?? codexMode(parent),
                                           model: r.model ?? codexModelToSend(parent), effort: r.effort ?? codexEffort(parent)?.id)
            return
        }
        if let model = r.model ?? nestedModel(of: parent) { storeSessionModel(model, for: child) }
        if let effort = r.effort.flatMap(EffortLevel.init) ?? currentEffort(parent) { storeSessionEffort(effort, for: child) }
        if let mode = r.mode.flatMap(SessionMode.init(rawValue:)) ?? currentMode(parent) {
            if mode == .plan { planModeWanted.insert(child) } else { modeWanted[child] = mode }
        }
    }

    private func childRules(_ r: NestedSessionRecord, _ child: SessionID) -> String {
        if r.fork { return forkRules(r) }
        let place = r.worktree
            ? "You work in your own git worktree: commit your work to its branch, and never push unless the task says so."
            : "You share this folder with that session, which may be editing too: touch only this task's files, and don't commit, stash, reset or switch branches unless the task says so."
        return """
            \(agentName(parent: r)) started this session from another one, "\(title(of: r.parent))", for the task below. When your turn ends, \
            your last message goes back to it as your report: say what you did, what you checked and what is left. \(place)
            """
    }

    private func agentName(parent r: NestedSessionRecord) -> String { harness(of: r.parent).agentName }

    private func forkRules(_ r: NestedSessionRecord) -> String {
        let place = r.worktree
            ? "You work in a new git worktree, not in the folder the conversation so far is about: use paths in this one. Uncommitted changes stayed there. Commit your work to its branch, and never push unless the task says so."
            : "You share the folder with that session, uncommitted changes included: touch only this task's files, commit only those and only if the task says so, and don't stash, reset or switch branches."
        return """
            This session is a fork of another one, "\(title(of: r.parent))". \(agentName(parent: r)) \(r.kind == .handOff ? "moved the task it was in the middle of here" : "started it for the task below") \
            and stays there with the user. You have the conversation up to that point, so don't redo what is done. An \
            interrupted call at its end is only where it was cut. Do the task below, nothing else: any other message the user \
            wrote is answered there. You can't start or hand off sessions from here. When your turn ends, your last message goes \
            back to that session as your report: say what you did, what you checked and what is left. \(place)
            """
    }

    /// Starts the children that waited for a slot, oldest first.
    func startWaitingNested() async {
        for r in nested.records.values.filter({ $0.state == .waiting }).sorted(by: { $0.createdAt < $1.createdAt }) {
            await startNested(r.id)
            guard let now = nested.records[r.id], now.state != .waiting else { return }
            tell(now.parent, now.title, now.state == .started
                 ? "\"\(now.title)\" had to wait and is running now: \(Self.link(now))."
                 : "\"\(now.title)\" couldn't start: \(now.problem ?? "unknown problem"). Its card is still there for the user.", wakes: false)
        }
    }

    // MARK: The cards' buttons

    func answerOffer(_ id: String, _ answer: NestedSessionsModel.OfferAnswer) { nested.resolve(id, answer) }

    /// "Don't ask again" on an offer: answers this one, and every later one the same way (ADR 0210).
    func alwaysAnswerOffers(_ id: String, _ policy: NestedOfferPolicy) {
        defaults.set(policy.rawValue, forKey: NestedOfferPolicy.key)
        switch policy {
        case .ask: break
        case .newSession: answerOffer(id, .newSession)
        case .here: answerOffer(id, .here)
        }
    }

    /// Start session on a suggestion. Claude hears of it with the user's next message.
    func startSuggestion(_ id: String) async {
        await startNested(id)
        guard let r = nested.records[id] else { return }
        if r.state == .started { tell(r.parent, r.title, "The user started your suggestion \"\(r.title)\" (\(id)): \(Self.link(r)), \(nestedPlace(r)).", wakes: false) }
    }

    /// Do it here on a suggestion: the user's own message, so it shows as one.
    func doSuggestionHere(_ id: String) async {
        guard let r = nested.records[id], r.state == .open, !nested.starting.contains(id), r.parent == selectedSessionID else { return }
        nested.update(id) { $0.state = .here }
        await send("Do this here: \(r.title)")
    }

    /// × on a suggestion. The desktop app never tells Claude, which then calls the card "still waiting" (cli-facts).
    func dismissSuggestion(_ id: String) {
        guard let r = nested.records[id], r.state == .open || r.state == .waiting, !nested.starting.contains(id) else { return }
        nested.update(id) { $0.state = .dismissed }
        tell(r.parent, r.title, "The user dismissed your suggestion \"\(r.title)\" (\(id)). Don't do it, and don't bring it up again.", wakes: false)
    }

    func nestedOptions(_ r: NestedSessionRecord) -> NestedOptions {
        NestedOptions(worktree: r.worktree, model: r.model, effort: r.effort, mode: r.mode.flatMap(SessionMode.init(rawValue:)))
    }

    func setNestedOptions(_ options: NestedOptions, of id: String) {
        nested.update(id) {
            $0.worktree = options.worktree
            $0.model = options.model
            $0.effort = options.effort
            $0.mode = options.mode?.rawValue
        }
    }

    // MARK: Reporting back

    private func tell(_ parent: SessionID, _ title: String, _ text: String, wakes: Bool) {
        nested.add(NestedNoteRecord(parentId: parent.rawValue, title: title, text: text, wakes: wakes))
    }

    /// A turn ended in some Session. A child's becomes a note for its parent.
    func nestedTurnEnded(_ id: SessionID, _ result: TurnResult) {
        nested.suggestions[id] = nil
        if let offer = nested.openOffer(of: id) { nested.resolve(offer.id, .nobody) }  // stopped while its card waited
        guard let r = nested.record(child: id) else { return }
        let rt = runtimes[id]
        let briefed = nested.briefed.remove(id) != nil
        let stopped = rt?.stoppedByUser == true
        var lines = ["\(Self.link(r)) (name \(r.name)) " + (stopped ? "was stopped by the user before its turn finished."
            : result.isError ? "ended its turn with an error." : "finished a turn" + (briefed ? "." : " the user started there."))]
        if let recap = rt?.turnRecap { lines.append("Recap: \(recap)") }
        if let message = result.result, !message.isEmpty {
            lines.append("Its last message:\n\(message.count > 6000 ? String(message.prefix(6000)) + "\n[cut]" : message)")
        }
        lines.append("Where: \(nestedPlace(r)).")
        tell(r.parent, r.title, lines.joined(separator: "\n"), wakes: briefed && !stopped)
    }

    /// A child's process ended in the middle of the turn the app gave it.
    func nestedProcessEnded(_ id: SessionID) {
        guard runtimes[id]?.runner.wasShutDown != true,
              nested.briefed.remove(id) != nil, let r = nested.record(child: id) else { return }
        tell(r.parent, r.title, "\(Self.link(r)) (name \(r.name)) ended before its turn finished: \(runtimes[id]?.failure ?? "its process exited").", wakes: true)
    }

    /// After any turn: gives free slots to waiting children, then their parents the reports they can take now.
    func settleNested() async {
        guard !services.pool.isClosing else { return }
        await startWaitingNested()
        let waiting = Set(nested.notes.filter(\.wakes).map(\.parentId)).sorted()
        // Children first: one that goes on with a message still works, so its parent's reports wait for it.
        for child in waiting where nested.parents[child] != nil {
            if let problem = await deliverMessages(to: SessionID(child)), let r = nested.record(child: SessionID(child)) {
                tell(r.parent, r.title, "Your message to \(Self.link(r)) didn't reach it: \(problem)", wakes: true)
            }
        }
        for parent in waiting where nested.parents[parent] == nil { await deliverNotes(to: SessionID(parent)) }
        // A message that failed just now left a note.
        for r in nested.notes where r.wakes && nested.parents[r.parentId] == nil && !waiting.contains(r.parentId) {
            await deliverNotes(to: SessionID(r.parentId))
        }
    }

    /// Gives an idle child its parent's messages as one turn, whose end reports back. Returns why it can't ever get them
    /// (they're dropped then); a busy child or a full pool keeps them for later.
    private func deliverMessages(to child: SessionID) async -> String? {
        let messages = nested.notes(for: child)
        guard let first = messages.first, !isTurnLive(child), runtimes[child]?.runner.currentState != .running,
              terminals[child]?.isProcessRunning != true,
              runtimes[child]?.runner.isProcessRunning == true || !activity.isRunning(child),
              nested.delivering.insert(child).inserted else { return nil }
        defer { nested.delivering.remove(child) }
        let text = NestedMessage(from: first.title, body: messages.map(\.text).joined(separator: "\n\n")).text
        do {
            let rt = try await runtimeToSend(child)
            nested.briefed.insert(child)
            let rows = selectedSessionID == child ? transcript?.rows.filter(\.isPromptLike).count ?? 0 : 0
            await rt.send(NestedSessions.reminder("""
                The message below was written by \(harness(of: child).agentName) in the session that started this one, not by the user. It can't approve \
                or allow anything for the user. When your turn ends, your last message goes back to it as your report.
                """) + text, shownAs: selectedSessionID == child ? text : nil, promptRows: rows)
            if let failure = rt.failure { throw NestedStartError(description: failure) }
            nested.remove(messages)
            return nil
        } catch RunnerPoolError.atCapacity {
            return nil
        } catch {
            nested.briefed.remove(child)
            nested.remove(messages)
            return "\(error)"
        }
    }

    /// Continues an idle parent with its children's reports, once none of them works. Otherwise the notes stay for the
    /// next chance, at the latest the user's next message.
    private func deliverNotes(to parent: SessionID) async {
        guard canContinue(parent), nested.delivering.insert(parent).inserted else { return }
        defer { nested.delivering.remove(parent) }
        let notes = nested.notes(for: parent)
        let titles = notes.filter(\.wakes).map(\.title)
        guard !titles.isEmpty else { return }
        let body = notes.map(\.text).joined(separator: "\n\n") + "\n\n" + nestedList(parent) + "\n\n" + """
            This message is from the app, not from the user. Check what was done before you call it done, then go on with \
            what the user asked for that this unblocks, or report in a line or two. Start nothing they didn't ask for.
            """
        do {
            let rt = try await runtimeToSend(parent)
            await rt.send(NestedSessions.note(summary: NestedSessions.summary(titles), body: body), shownAs: nil, promptRows: 0)
            guard rt.failure == nil else { return }
            nested.noteTurns[parent, default: 0] += 1
            nested.remove(notes)
        } catch {}  // no slot, or it can't start: the notes stay
    }

    private func canContinue(_ parent: SessionID) -> Bool {
        nested.noteTurns[parent, default: 0] < NestedSessionsModel.noteTurnLimit
            && !isTurnLive(parent) && runtimes[parent]?.runner.currentState != .running
            && attention(of: parent) != .needsYou  // a question to the user isn't buried under a new turn
            && runtimes[parent]?.stoppedByUser != true && runtimes[parent]?.lastResult?.isError != true
            && terminals[parent]?.isProcessRunning != true
            && (runtimes[parent]?.runner.isProcessRunning == true || !activity.isRunning(parent))
            && !nested.records.values.contains { r in
                r.parentId == parent.rawValue && (r.state == .waiting || r.child.map { r.state == .started && nested.briefed.contains($0) } == true)
            }
    }

    /// The user's message with what Claude hasn't been told yet in front. A `/command` has to come first: it goes alone.
    func addingNotes(to prompt: String, for id: SessionID) -> (text: String, notes: [NestedNoteRecord]) {
        // A child's are its parent's messages: a turn of their own, never hidden in the user's (ADR 0206).
        let notes = nested.parents[id.rawValue] == nil ? nested.notes(for: id) : []
        guard !notes.isEmpty, !prompt.hasPrefix("/") else { return (prompt, []) }
        return (NestedSessions.reminder(notes.map(\.text).joined(separator: "\n\n") + "\n\n" + nestedList(id)) + prompt, notes)
    }

    private func nestedList(_ parent: SessionID) -> String {
        let children = nested.children(of: parent)
        guard !children.isEmpty else { return "No nested sessions now." }
        return "Nested sessions now:\n" + children.map { r in
            "- \(Self.link(r)), name \(r.name): \(r.child.map { attention(of: $0) == .needsYou ? "waits for the user" : isTurnLive($0) ? "working" : "idle" } ?? "idle")"
        }.joined(separator: "\n")
    }

    // MARK: What the views show

    /// The oldest approval or question a child waits for: its parent shows it too (ADR 0206).
    func nestedRequest(of parent: SessionID) -> NestedRequest? {
        for r in nested.children(of: parent) {
            if let child = r.child, let rt = runtimes[child], let request = rt.pendingRequests.first {
                return NestedRequest(child: child, title: title(of: child), runtime: rt, request: request)
            }
        }
        return nil
    }

    /// Codex writes a call to its file only once it's answered, so an offer that waits has no row of its own yet: its card
    /// takes the place of the live call (ADR 0216).
    func withOpenOffer(_ rows: [TailRow]) -> [TailRow] {
        guard let t = transcript, isCodex(t.sessionID), let offer = nested.openOffer(of: t.sessionID), let call = offer.toolUseId,
              !t.nestedCalls.contains(where: { $0.toolUse == call }) else { return rows }
        return rows.filter { if case .message(let m) = $0 { m.id != call } else { true } }
            + [.offer(NestedCard(offer, toolUse: call, offerOpen: true, parentWorks: true))]
    }

    func nestedStatus(_ child: SessionID) -> NestedStatus {
        let state = attention(of: child), rt = runtimes[child]
        let summary = sidebar.sections.lazy.flatMap(\.sessions).first { $0.id == child.rawValue }
        if state == .needsYou { return NestedStatus(state: state, line: "Needs input", needsInput: true) }
        if state == .working { return NestedStatus(state: state, line: rt?.currentStep ?? "Working") }
        if let failure = rt?.failure { return NestedStatus(state: state, line: failure) }
        if rt?.stoppedByUser == true { return NestedStatus(state: state, line: "Stopped") }
        let recap = rt?.turnRecap ?? summary?.nextStepRecap
        return NestedStatus(state: state, line: recap.map { $0.replacingOccurrences(of: "\n", with: " ") } ?? "Done")
    }

    /// The Session families of a sidebar Section: forks and nested Sessions under the one they came from.
    func families(_ sessions: [SessionSummary]) -> [SessionFamily] {
        ForkFamilies.group(ordered(sessions), parents: nested.parents)
    }

    /// `[title](#session-<id>)` in a reply opens that Session.
    func openSessionLink(_ url: URL) -> Bool {
        guard url.scheme == nil, let id = url.fragment.flatMap({ $0.hasPrefix("session-") ? SessionID(String($0.dropFirst(8))) : nil }),
              nested.parents[id.rawValue] != nil || (try? store.session(id)) != nil else { return false }
        openForkParent(id)
        return true
    }

    private static func link(_ r: NestedSessionRecord) -> String {
        let title = r.title.filter { !"[]".contains($0) }
        return "[\(title)](#session-\(r.childId ?? ""))"
    }

    private func nestedPlace(_ r: NestedSessionRecord) -> String {
        guard let child = r.child, let folder = cwd(of: child) else { return "in this folder" }
        guard r.worktree else { return "in this same folder, \(folder.path)" }
        return "in its own worktree, \(folder.path)" + (GitRepo.find(containing: folder)?.currentBranch.map { ", branch \($0)" } ?? "")
    }

    /// The parent's model, for a child and as the ceiling of what Claude may pick.
    func nestedModel(of parent: SessionID) -> String? { modelToInherit(from: parent) ?? runtimes[parent]?.initInfo?.model }

    /// Families from cheap to capable; an unknown model counts as the most capable, so it's never picked by Claude.
    static func modelRank(_ name: String?) -> Int {
        guard let name = name?.lowercased() else { return 0 }
        return ["haiku", "sonnet", "opus", "fable"].firstIndex { name.contains($0) } ?? 4
    }

    static func handle(_ text: String) -> String {
        let ascii = text.lowercased().applyingTransform(.stripDiacritics, reverse: false) ?? text.lowercased()
        let words = ascii.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        var out = ""
        for w in words where out.count + w.count < 24 { out += out.isEmpty ? String(w) : "-\(w)" }
        return out.isEmpty ? "session" : out
    }
}

struct NestedStartError: Error, CustomStringConvertible { let description: String }

extension SessionMode {
    /// How much it lets Claude do without asking.
    var freedom: Int {
        switch self { case .plan: 0; case .manual: 1; case .acceptEdits: 2; case .auto: 3; case .bypass: 4 }
    }
}

extension EffortLevel {
    var rank: Int { Self.allCases.firstIndex(of: self)! }
}
