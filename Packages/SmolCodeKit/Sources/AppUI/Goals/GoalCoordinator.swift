import AppCore
import Foundation
import Observation
import ReadModel
import Runners
import SessionIndex

/// Works towards the Sessions' goals (ADR 0226): starts one once no turn runs, follows it, pauses it at its limit, and says how it ended.
/// What each goal is and how long it took is `GoalsModel`'s.
@MainActor @Observable
final class GoalCoordinator {
    struct Needs {
        /// The Session's transcript, if it's the open one.
        var transcript: @MainActor (SessionID) -> TranscriptModel?
        var runsInTerminal: @MainActor (SessionID) -> Bool
        /// The app is quitting.
        var isClosing: @MainActor () -> Bool
        /// When the plan's limit that was reached resets, in words.
        var planResetText: @MainActor (SessionID) -> String?
        /// The app's status line.
        var show: @MainActor (String) -> Void
        /// Takes this text from the status line, if it's what shows.
        var clear: @MainActor (String) -> Void
    }

    private static let noGoal = "No goal is set. Write what should be true when it’s done: /goal <objective>"

    /// The selected Session's is open under the field.
    var isShown = false
    @ObservationIgnored private var limits: [String: Task<Void, Never>] = [:]
    /// Why the app halted a goal, until the Runner says it did.
    @ObservationIgnored private var haltReasons: [String: String] = [:]
    @ObservationIgnored private var starting: Set<String> = []
    /// Sessions whose goal is being told how commands ended.
    @ObservationIgnored private var telling: Set<SessionID> = []

    @ObservationIgnored private let goals: GoalsModel
    @ObservationIgnored private let store: SessionIndexStore
    @ObservationIgnored private let harnesses: HarnessRegistry
    @ObservationIgnored private let processes: RuntimeCoordinator
    @ObservationIgnored private let prompts: PromptCoordinator
    @ObservationIgnored private let composer: ComposerStore
    @ObservationIgnored private let nested: NestedSessionsModel
    @ObservationIgnored private let commandNotes: CommandNotesStore
    @ObservationIgnored private let needs: Needs

    init(goals: GoalsModel, store: SessionIndexStore, harnesses: HarnessRegistry, processes: RuntimeCoordinator, prompts: PromptCoordinator,
         composer: ComposerStore, nested: NestedSessionsModel, commandNotes: CommandNotesStore, needs: Needs) {
        self.goals = goals
        self.store = store
        self.harnesses = harnesses
        self.processes = processes
        self.prompts = prompts
        self.composer = composer
        self.nested = nested
        self.commandNotes = commandNotes
        self.needs = needs
    }

    // MARK: What the user does

    /// `/goal <objective>` sets one, `/goal` alone shows it.
    func command(_ args: String, in id: SessionID) async {
        let objective = args.trimmingCharacters(in: .whitespacesAndNewlines)
        if objective.isEmpty {
            if goals[id] == nil { needs.show(Self.noGoal) } else { isShown = true }
            return
        }
        await set(objective, for: id)
    }

    /// Sets a goal in place of the one there was. During a turn it waits for that to end.
    func set(_ objective: String, for id: SessionID) async {
        if nested.record(child: id) != nil {
            needs.show("Couldn't set a goal: a nested Session can’t have one yet.")
            composer.prefill = "/goal " + objective
            return
        }
        let wasRunning = goals[id]?.state == .running
        goals[id] = SessionGoal(objective: objective)
        needs.clear(Self.noGoal)
        showStarting(id)
        if wasRunning { await halt(id) }
        await startWaiting(id)
    }

    /// The same goal in other words: it keeps its time and turns.
    func edit(_ objective: String, of id: SessionID) async {
        guard var goal = goals[id], !objective.isEmpty, objective != goal.objective else { return }
        let wasRunning = goal.state == .running
        goal.objective = objective
        if goal.state == .met { goal.state = .paused(reason: nil, needsUser: false) }
        if wasRunning { goal.state = .waiting }
        goals[id] = goal
        showStarting(id)
        if wasRunning {
            await halt(id)
            await startWaiting(id)
        }
    }

    func resume(_ id: SessionID) async {
        guard goals[id]?.isOpen == false else { return }
        goals[id]?.state = .waiting
        goals[id]?.workedThisTime = 0
        await startWaiting(id)
    }

    /// The running turn finishes first.
    func pause(_ id: SessionID) async {
        if goals[id]?.state == .waiting { goals[id]?.state = .paused(reason: nil, needsUser: false) } else { await halt(id) }
    }

    func end(_ id: SessionID) async {
        let wasRunning = goals[id]?.state == .running
        goals[id] = nil
        if wasRunning { await halt(id) }
    }

    func limit(_ id: SessionID, to limit: TimeInterval?) {
        goals[id]?.limit = limit
        watchLimit(id)
    }

    private func halt(_ id: SessionID) async {
        guard let rt = processes[id], rt.runner.isProcessRunning else { return }
        do { try await rt.runner.haltGoal() } catch { needs.show("Couldn't pause the goal: \(error)") }
    }

    // MARK: What becomes of it

    /// Before the turn is stopped: one that waited for it doesn't start then.
    func stoppedByUser(_ id: SessionID) {
        if goals[id]?.state == .waiting { goals[id]?.state = .paused(reason: nil, needsUser: false) }
    }

    /// The goal's line in the transcript. It has the objective already when the goal goes on.
    private static func line(_ goal: SessionGoal) -> String? { goal.hasRun ? nil : "/goal " + goal.objective }

    /// Its line while its process starts, with the objective it has now.
    private func showStarting(_ id: SessionID) {
        guard starting.contains(id.rawValue), processes[id]?.runner.isProcessRunning != true, let line = goals[id].flatMap(Self.line) else { return }
        prompts.show(starting: .init(text: line), in: id)
    }

    /// Starts a goal that waits, once no turn runs.
    func startWaiting(_ id: SessionID) async {
        guard let goal = goals[id], goal.state == .waiting, !needs.isClosing(),
              processes[id]?.isTurnActive != true, processes[id]?.runner.isProcessRunning != true || processes[id]?.runner.currentState == .idle,
              !needs.runsInTerminal(id), starting.insert(id.rawValue).inserted else { return }
        defer { starting.remove(id.rawValue) }
        var t: TranscriptModel? { needs.transcript(id) }
        t?.notePromptSent()
        if processes[id]?.runner.isProcessRunning != true { showStarting(id) }
        var hadRun = goal.hasRun
        do {
            let rt = try await processes.start(id)
            prompts.show(starting: nil, in: id)
            // As it is by now: it can have been edited, or another one set, while the process started.
            guard let goal = goals[id], goal.state == .waiting else { t?.notePromptSent(false); return }
            hadRun = goal.hasRun
            goals[id]?.state = .running
            goals[id]?.hasRun = true
            try await rt.pursue(goal.objective, resuming: goal.hasRun, shownAs: Self.line(goal), promptRows: t?.rows.count(where: \.isPromptLike) ?? 0)
        } catch {
            prompts.show(starting: nil, in: id)
            t?.notePromptSent(false)
            goals[id]?.state = .paused(reason: "it couldn’t start", needsUser: false)
            goals[id]?.hasRun = hadRun
            needs.show("Couldn't start the goal: \(error)")
        }
    }

    func changed(_ event: GoalEvent, in id: SessionID) {
        switch event {
        case .adopted(let objective):
            goals[id] = SessionGoal(objective: objective, state: .running, hasRun: true)
            runClock(id, processes[id]?.runner.currentState == .running)
        case .turn:
            goals[id]?.turns += 1
            Task { await tellOfCommands(id) }
        case .halted(let end): halted(end, in: id)
        }
    }

    private func halted(_ end: GoalEnd, in id: SessionID) {
        runClock(id, false)
        let given = haltReasons.removeValue(forKey: id.rawValue)
        // Ended, replaced or edited meanwhile: the old one says nothing any more.
        guard let goal = goals[id], goal.state == .running else {
            if goals[id]?.state == .waiting { Task { await startWaiting(id) } }
            return
        }
        let reason: String? = switch end {
        case .met: nil
        case .stopped: given
        case .blocked: "\(harnesses.harness(of: id).agentName) needs something from you to go on"
        case .noProgress: "several turns in a row did nothing but talk"
        case .usageLimit: "the plan’s usage limit was reached" + (needs.planResetText(id).map { "; it resets \($0)" } ?? "")
        case .failed(let why): why.map { "it failed: \($0)" } ?? "a turn failed"
        case .processEnded: needs.isClosing() ? GoalsModel.closed : "\(harnesses.harness(of: id).agentName)’s process ended"
        }
        goals[id]?.state = end == .met ? .met : .paused(reason: reason, needsUser: end == .blocked)
        guard end == .met || reason != nil, end != .processEnded else { return }
        // Its last lines are written a moment after the turn's end.
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            let file = harnesses.driver(of: id).transcriptFile(of: id, record: (try? store.session(id)) ?? nil)
            var (end, reason) = (end, reason)
            if end == .met, await !harnesses.driver(of: id).goalWasMet(in: file) {
                (end, reason) = (.blocked, "\(harnesses.harness(of: id).agentName) judged that it can’t be met")
                if goals[id]?.state == .met { goals[id]?.state = .paused(reason: reason, needsUser: false) }
            }
            let size = file.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? UInt64 } ?? 0
            goals.add(GoalOutcome(anchor: size, text: end == .met ? "\(harnesses.harness(of: id).agentName) reports the goal met" : "Goal paused: \(reason ?? "")",
                                  worked: goal.worked, turns: goal.turns, isMet: end == .met), to: id)
        }
    }

    /// Follows the Session's state: time it waits for the user isn't work.
    func runClock(_ id: SessionID, _ runs: Bool) {
        let runs = runs && goals[id]?.state == .running
        guard runs != goals.clockRuns(id) else { return }
        goals.runClock(id, runs)
        watchLimit(id)
    }

    private func watchLimit(_ id: SessionID) {
        limits.removeValue(forKey: id.rawValue)?.cancel()
        guard goals.clockRuns(id), let goal = goals[id], let limit = goal.limit else { return }
        let left = limit - goal.workedThisTime - goals.sinceClock(id)
        limits[id.rawValue] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(left, 0)), clock: .suspending)
            guard !Task.isCancelled, let self, goals[id]?.state == .running else { return }
            haltReasons[id.rawValue] = "it worked for \(GoalText.duration(limit)), its limit"
            await halt(id)
        }
    }

    /// A goal may go on for hours without a message to take the notes along, so they join its turn. Between two turns they wait
    /// for the next one's start; they never start a turn.
    func tellOfCommands(_ id: SessionID) async {
        guard goals[id]?.state == .running, let rt = processes[id], telling.insert(id).inserted else { return }
        defer { telling.remove(id) }
        while goals[id]?.state == .running {
            let notes = commandNotes.waiting(for: id)
            guard !notes.isEmpty, (try? await rt.runner.tellRunningTurn(CommandNotes.reminder(notes))) == true else { return }
            commandNotes.delivered(notes.count, to: id)
        }
    }
}
