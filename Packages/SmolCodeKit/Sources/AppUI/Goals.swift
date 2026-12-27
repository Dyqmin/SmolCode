import AppCore
import Layouts
import ReadModel
import Runners
import SwiftUI

/// What a Session works towards, turn after turn (ADR 0226). The app's own record: no harness keeps how a goal ended where
/// it can be read without a process.
struct SessionGoal: Codable, Equatable {
    enum State: Codable, Equatable {
        /// It starts when the turn that runs is over.
        case waiting
        case running
        /// Only the user starts it again. `reason`: nil when they paused it.
        case paused(reason: String?, needsUser: Bool)
        case met
    }
    var objective: String
    var state = State.waiting
    /// It ran before: starting it again goes on with the same goal.
    var hasRun = false
    /// Working time in seconds, without what it waited for the user, and how much of it since it was last started.
    var worked: TimeInterval = 0
    var workedThisTime: TimeInterval = 0
    /// Pauses after working this long since it was last started; nil: no limit, unless the user picks one.
    var limit: TimeInterval?
    var turns = 0

    var isOpen: Bool { state == .waiting || state == .running }
}

/// How a goal came to rest, shown where the transcript was then.
struct GoalOutcome: Codable, Equatable {
    /// The transcript file's length at the time.
    var anchor: UInt64
    var text: String
    var worked: TimeInterval
    var turns: Int
    var isMet: Bool
}

@MainActor @Observable
final class GoalsModel {
    struct Record: Codable, Equatable {
        var goal: SessionGoal?
        var outcomes: [GoalOutcome] = []
    }
    static let outcomeLimit = 20
    private static let key = "goals"

    private(set) var records: [String: Record]
    /// When a goal's clock began to run. It stands still while the Mac sleeps.
    fileprivate(set) var clocks: [String: SuspendingClock.Instant] = [:]
    @ObservationIgnored fileprivate var limits: [String: Task<Void, Never>] = [:]
    /// Why the app halted a goal, until the Runner says it did; and those the user ended.
    @ObservationIgnored fileprivate var haltReasons: [String: String] = [:]
    @ObservationIgnored fileprivate var starting: Set<String> = []
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        records = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:]
        // Nothing runs before the app does: the app crashed, or was quit before the Runner could say so.
        for (id, r) in records where r.goal?.isOpen == true {
            records[id]?.goal?.state = .paused(reason: Self.closed, needsUser: false)
        }
    }

    static let closed = "\(AppIdentity.name) was closed"

    subscript(_ id: SessionID) -> SessionGoal? {
        get { records[id.rawValue]?.goal }
        set {
            records[id.rawValue, default: Record()].goal = newValue
            save(id)
        }
    }

    func outcomes(of id: SessionID) -> [GoalOutcome] { records[id.rawValue]?.outcomes ?? [] }

    func add(_ outcome: GoalOutcome, to id: SessionID) {
        let all = Array((outcomes(of: id) + [outcome]).suffix(Self.outcomeLimit))
        records[id.rawValue, default: Record()].outcomes = all
        save(id)
    }

    /// The conversation was cut here.
    func forgetOutcomes(of id: SessionID, from offset: UInt64) {
        guard outcomes(of: id).contains(where: { $0.anchor >= offset }) else { return }
        records[id.rawValue]?.outcomes.removeAll { $0.anchor >= offset }
        save(id)
    }

    /// Working time until now.
    func worked(_ id: SessionID) -> TimeInterval { (self[id]?.worked ?? 0) + sinceClock(id) }

    fileprivate func sinceClock(_ id: SessionID) -> TimeInterval {
        clocks[id.rawValue].map { ($0.duration(to: .now) / .seconds(1)) } ?? 0
    }

    private func save(_ id: SessionID) {
        if records[id.rawValue] == Record() { records[id.rawValue] = nil }
        defaults.set(try? JSONEncoder().encode(records), forKey: Self.key)
    }
}

extension AppModel {
    // MARK: What the user does

    /// `/goal <objective>` sets one, `/goal` alone shows it.
    func goalCommand(_ args: String) async {
        guard let id = selectedSessionID else { return }
        let objective = args.trimmingCharacters(in: .whitespacesAndNewlines)
        if objective.isEmpty {
            if goals[id] == nil { processStatus = "No goal is set. Write what should be true when it’s done: /goal <objective>" } else { showGoal = true }
            return
        }
        await setGoal(objective, for: id)
    }

    /// Sets a goal in place of the one there was. During a turn it waits for that to end.
    func setGoal(_ objective: String, for id: SessionID) async {
        if nested.record(child: id) != nil {
            processStatus = "Couldn't set a goal: a nested Session can’t have one yet."
            composer.prefill = "/goal " + objective
            return
        }
        let wasRunning = goals[id]?.state == .running
        goals[id] = SessionGoal(objective: objective)
        if wasRunning { await halt(id) }
        await startWaitingGoal(id)
    }

    /// The same goal in other words: it keeps its time and turns.
    func editGoal(_ objective: String, of id: SessionID) async {
        guard var goal = goals[id], !objective.isEmpty, objective != goal.objective else { return }
        let wasRunning = goal.state == .running
        goal.objective = objective
        if goal.state == .met { goal.state = .paused(reason: nil, needsUser: false) }
        if wasRunning { goal.state = .waiting }
        goals[id] = goal
        if wasRunning {
            await halt(id)
            await startWaitingGoal(id)
        }
    }

    func resumeGoal(_ id: SessionID) async {
        guard goals[id]?.isOpen == false else { return }
        goals[id]?.state = .waiting
        goals[id]?.workedThisTime = 0
        await startWaitingGoal(id)
    }

    /// The running turn finishes first.
    func pauseGoal(_ id: SessionID) async {
        if goals[id]?.state == .waiting { goals[id]?.state = .paused(reason: nil, needsUser: false) } else { await halt(id) }
    }

    func endGoal(_ id: SessionID) async {
        let wasRunning = goals[id]?.state == .running
        goals[id] = nil
        if wasRunning { await halt(id) }
    }

    func limitGoal(_ id: SessionID, to limit: TimeInterval?) {
        goals[id]?.limit = limit
        watchGoalLimit(id)
    }

    private func halt(_ id: SessionID) async {
        guard let rt = runtimes[id], rt.runner.isProcessRunning else { return }
        do { try await rt.runner.haltGoal() } catch { processStatus = "Couldn't pause the goal: \(error)" }
    }

    // MARK: What becomes of it

    /// Before the turn is stopped: one that waited for it doesn't start then.
    func stoppedByUser(_ id: SessionID) {
        if goals[id]?.state == .waiting { goals[id]?.state = .paused(reason: nil, needsUser: false) }
    }

    /// Starts a goal that waits, once no turn runs.
    func startWaitingGoal(_ id: SessionID) async {
        guard let goal = goals[id], goal.state == .waiting, !services.pool.isClosing,
              runtimes[id]?.isTurnActive != true, runtimes[id]?.runner.isProcessRunning != true || runtimes[id]?.runner.currentState == .idle,
              terminals[id]?.isProcessRunning != true, goals.starting.insert(id.rawValue).inserted else { return }
        defer { goals.starting.remove(id.rawValue) }
        // The transcript has the objective already when the goal goes on.
        let shown = goal.hasRun ? nil : "/goal " + goal.objective
        var t: TranscriptModel? { transcript?.sessionID == id ? transcript : nil }
        t?.notePromptSent()
        if runtimes[id]?.runner.isProcessRunning != true, let shown { prompts.show(starting: .init(text: shown), in: id) }
        do {
            let rt = try await processes.start(id)
            prompts.show(starting: nil, in: id)
            guard goals[id]?.state == .waiting else { t?.notePromptSent(false); return }
            goals[id]?.state = .running
            goals[id]?.hasRun = true
            try await rt.pursue(goal.objective, resuming: goal.hasRun, shownAs: shown, promptRows: t?.rows.count(where: \.isPromptLike) ?? 0)
        } catch {
            prompts.show(starting: nil, in: id)
            t?.notePromptSent(false)
            goals[id]?.state = .paused(reason: "it couldn’t start", needsUser: false)
            goals[id]?.hasRun = goal.hasRun
            processStatus = "Couldn't start the goal: \(error)"
        }
    }

    func goalChanged(_ event: GoalEvent, in id: SessionID) {
        switch event {
        case .adopted(let objective):
            goals[id] = SessionGoal(objective: objective, state: .running, hasRun: true)
            runGoalClock(id, runtimes[id]?.runner.currentState == .running)
        case .turn:
            goals[id]?.turns += 1
            Task { await tellGoalOfCommands(id) }
        case .halted(let end): goalHalted(end, in: id)
        }
    }

    private func goalHalted(_ end: GoalEnd, in id: SessionID) {
        runGoalClock(id, false)
        let given = goals.haltReasons.removeValue(forKey: id.rawValue)
        // Ended, replaced or edited meanwhile: the old one says nothing any more.
        guard let goal = goals[id], goal.state == .running else {
            if goals[id]?.state == .waiting { Task { await startWaitingGoal(id) } }
            return
        }
        let reason: String? = switch end {
        case .met: nil
        case .stopped: given
        case .blocked: "\(agentName(id)) needs something from you to go on"
        case .noProgress: "several turns in a row did nothing but talk"
        case .usageLimit: "the plan’s usage limit was reached" + (planResetText(for: id).map { "; it resets \($0)" } ?? "")
        case .failed(let why): why.map { "it failed: \($0)" } ?? "a turn failed"
        case .processEnded: services.pool.isClosing ? GoalsModel.closed : "\(agentName(id))’s process ended"
        }
        goals[id]?.state = end == .met ? .met : .paused(reason: reason, needsUser: end == .blocked)
        guard end == .met || reason != nil, end != .processEnded else { return }
        // Its last lines are written a moment after the turn's end.
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            let file = driver(of: id).transcriptFile(of: id, record: (try? store.session(id)) ?? nil)
            var (end, reason) = (end, reason)
            if end == .met, await !driver(of: id).goalWasMet(in: file) {
                (end, reason) = (.blocked, "\(agentName(id)) judged that it can’t be met")
                if goals[id]?.state == .met { goals[id]?.state = .paused(reason: reason, needsUser: false) }
            }
            let size = file.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? UInt64 } ?? 0
            goals.add(GoalOutcome(anchor: size, text: end == .met ? "\(agentName(id)) reports the goal met" : "Goal paused: \(reason ?? "")",
                                  worked: goal.worked, turns: goal.turns, isMet: end == .met), to: id)
        }
    }

    /// Follows the Session's state: time it waits for the user isn't work.
    func runGoalClock(_ id: SessionID, _ runs: Bool) {
        let runs = runs && goals[id]?.state == .running
        guard runs != (goals.clocks[id.rawValue] != nil) else { return }
        if runs {
            goals.clocks[id.rawValue] = .now
        } else {
            let since = goals.sinceClock(id)
            goals.clocks[id.rawValue] = nil
            if var goal = goals[id] {
                goal.worked += since
                goal.workedThisTime += since
                goals[id] = goal
            }
        }
        watchGoalLimit(id)
    }

    private func watchGoalLimit(_ id: SessionID) {
        goals.limits.removeValue(forKey: id.rawValue)?.cancel()
        guard goals.clocks[id.rawValue] != nil, let goal = goals[id], let limit = goal.limit else { return }
        let left = limit - goal.workedThisTime - goals.sinceClock(id)
        goals.limits[id.rawValue] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(left, 0)), clock: .suspending)
            guard !Task.isCancelled, let self, goals[id]?.state == .running else { return }
            goals.haltReasons[id.rawValue] = "it worked for \(GoalText.duration(limit)), its limit"
            await halt(id)
        }
    }
}

enum GoalText {
    /// In minutes: a goal runs for long, and the pill ticks once a minute.
    static func duration(_ t: TimeInterval) -> String {
        let minutes = Int(t) / 60
        if minutes < 1 { return "less than a minute" }
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    static func short(_ t: TimeInterval) -> String { t < 60 ? "< 1 min" : duration(t) }

    static func summary(worked: TimeInterval, turns: Int) -> String {
        duration(worked) + (turns > 0 ? ", \(turns) \(turns == 1 ? "turn" : "turns")" : "")
    }
}

// MARK: Views

/// "Goal · 42 min" under the field, while the Session has one that isn't met; a click shows it.
struct GoalButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID

    var body: some View {
        @Bindable var model = model
        if let goal = model.goals[id] {
            Button { model.showGoal.toggle() } label: {
                HStack(spacing: theme.spacing.xs + theme.spacing.xxs) {
                    Image(systemName: "target")
                    if goal.state == .running {
                        TimelineView(.everyMinute) { _ in
                            HStack(spacing: theme.spacing.xs) {
                                Text("Goal · \(GoalText.short(model.goals.worked(id)))")
                                if let limit = model.planWarning(for: id) {
                                    Text("· \(limit.short) \(limit.share)").foregroundStyle(UsageLevel.critical.fill)
                                        .accessibilityLabel("\(limit.name) \(limit.share) used")
                                }
                            }
                            .monospacedDigit()
                        }
                    } else {
                        Text(Self.label(goal.state))
                    }
                }
            }
            .buttonStyle(ControlPillStyle(on: model.showGoal))
            .fixedSize()
            .help(goal.objective)
            .popover(isPresented: $model.showGoal, arrowEdge: .top) { GoalPanel(id: id).themedPresentation(theme) }
        }
    }

    static func label(_ state: SessionGoal.State) -> String {
        switch state {
        case .waiting: "Goal starts after this turn"
        case .running: "Goal"
        case .paused: "Goal paused"
        case .met: "Goal met"
        }
    }
}

private struct GoalPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let id: SessionID
    @State private var edited: String?
    private static let limits: [TimeInterval] = [1800, 3600, 7200, 4 * 3600, 8 * 3600]

    var body: some View {
        if let goal = model.goals[id] {
            VStack(alignment: .leading, spacing: theme.spacing.m) {
                Text(GoalButton.label(goal.state)).fontWeight(.medium)
                if let edited {
                    TextField("What should be true when it’s done?", text: Binding(get: { edited }, set: { self.edited = $0 }), axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(2...8).onSubmit(save)
                } else {
                    ScrollView { Text(goal.objective).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 160).fixedSize(horizontal: false, vertical: true)
                }
                if case .paused(let reason?, _) = goal.state {
                    Text("Paused because \(reason).").foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                if goal.isOpen, let limit = model.planWarning(for: id) {
                    Text("\(limit.name): \(limit.share) used. \(limit.reset). The goal pauses if it runs out.")
                        .foregroundStyle(UsageLevel.critical.fill).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    TimelineView(.everyMinute) { _ in
                        Text("Worked \(GoalText.summary(worked: model.goals.worked(id), turns: goal.turns))").monospacedDigit().foregroundStyle(.textSecondary)
                    }
                    Spacer(minLength: theme.spacing.m)
                    if goal.state != .met {
                        Picker("Limit", selection: Binding(get: { goal.limit }, set: { model.limitGoal(id, to: $0) })) {
                            Text("No limit").tag(TimeInterval?.none)
                            Divider()
                            ForEach(Self.limits, id: \.self) { Text("Pauses after \(GoalText.duration($0))").tag(TimeInterval?.some($0)) }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
                HStack(spacing: theme.spacing.s) {
                    Button("End Goal") { act { await model.endGoal(id) } }.buttonStyle(.wash)
                    Spacer(minLength: theme.spacing.m)
                    if edited != nil {
                        Button("Cancel") { edited = nil }.buttonStyle(.wash)
                        Button("Save", action: save).buttonStyle(.washProminent)
                    } else {
                        Button("Edit") { edited = goal.objective }.buttonStyle(.wash)
                        if goal.isOpen {
                            Button("Pause") { act { await model.pauseGoal(id) } }.buttonStyle(.wash)
                                .help("The running turn finishes first. Stop ends it at once.")
                        } else {
                            Button("Resume") { act { await model.resumeGoal(id) } }.buttonStyle(.washProminent)
                        }
                    }
                }
            }
            .font(.ui(size: theme.type.ui))
            .padding(theme.spacing.m)
            .frame(width: 400)
        }
    }

    private func save() {
        let text = (edited ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        edited = nil
        Task { await model.editGoal(text, of: id) }
    }

    private func act(_ work: @escaping @MainActor () async -> Void) {
        model.showGoal = false
        Task { await work() }
    }
}

/// How a goal came to rest, under the last row it wrote.
struct GoalOutcomeView: View {
    let outcome: GoalOutcome
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.spacing.xs) {
            Image(systemName: outcome.isMet ? "target" : "pause.circle")
            Text(outcome.text).fixedSize(horizontal: false, vertical: true)
            Text("· " + GoalText.summary(worked: outcome.worked, turns: outcome.turns)).foregroundStyle(.textTertiary).fixedSize()
        }
        .font(.reply(size: theme.type.secondary))
        .foregroundStyle(.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, theme.spacing.l)
        .accessibilityElement(children: .combine)
    }
}
