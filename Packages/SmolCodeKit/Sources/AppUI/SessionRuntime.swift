import AppCore
import Foundation
import Processes
import ReadModel
import Runners

/// Finds a CLI's executable (`claude`, `codex`) on the given PATH (the shell's, once read; ADR 0171), then in known install
/// locations. Resolving never spawns anything.
enum CLIExecutable {
    static func locate(_ name: String = "claude", environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        // `-claudeExecutable PATH` (or `-codexExecutable`): another executable, e.g. `scripts/fake-claude` replaying scripted replies.
        if let path = UserDefaults.standard.string(forKey: name + "Executable"), FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var dirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"]
        for dir in dirs {
            let path = (dir as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }
}

/// Process services shared by every Runner: the supervisor (process groups, Marker, Ledger) and the pool
/// (idle timeout, concurrency limit). Created lazily, so launching and browsing spawn nothing.
@MainActor
final class RunnerServices {
    let ledger: FileProcessLedger
    let supervisor: ProcessSupervisor
    let pool: RunnerPool
    /// The last reap/audit result, for the debug view.
    private(set) var lastAudit: String?
    private(set) var lastAuditAt: Date?
    /// Its registry follows the Accounts' live-session folders (ADR 0109).
    var locks: FileSessionLock
    /// `claude`: found on the app's own PATH at first, then again on the shell's once `ready()` has read it.
    private(set) var executable: URL?
    /// What every child gets (ADR 0171): the app's own environment, with the shell's `PATH` once `ready()` has read it.
    private(set) var environment: ResolvedEnvironment
    private let shellEnvironment: LoginShellResolver
    private var isReady = false
    /// How long after the first use of a remembered `PATH` the shell is read again: out of the way of what's starting.
    private let refreshDelay: Duration

    init(support: URL, app: [String: String] = ProcessInfo.processInfo.environment, refreshDelay: Duration = .seconds(5)) {
        self.refreshDelay = refreshDelay
        environment = ResolvedEnvironment(values: app, note: "not read yet")
        ledger = FileProcessLedger(directory: support)
        supervisor = ProcessSupervisor(ledger: ledger)
        pool = RunnerPool()
        locks = FileSessionLock(locksDirectory: support.appending(path: "locks"))
        executable = CLIExecutable.locate()
        shellEnvironment = LoginShellResolver(supervisor: supervisor, app: app, saved: ShellPATHFile(directory: support))
    }

    /// Waits for the shell's `PATH` (on first use, so viewing spawns nothing), then finds `claude` on it, in case it's
    /// installed by nvm, fnm, mise or Volta. Call before spawning a child. The `PATH` an earlier launch saved is used at
    /// once, and the shell read a moment later, for later starts. Before using a harness's CLI, call `ready(for:)` instead.
    @discardableResult
    func ready() async -> RunnerServices {
        guard !isReady else { return self }
        let resolved = await shellEnvironment.environment()
        if !isReady {
            use(resolved)
            isReady = true
            if resolved.source == .remembered {
                Task { [weak self, refreshDelay] in
                    try? await Task.sleep(for: refreshDelay)
                    await self?.replaceRememberedPATH()
                }
            }
        }
        return self
    }

    /// `ready()` for whatever runs `driver`'s CLI. If that isn't found on a `PATH` an earlier launch saved, the shell is read
    /// first: the CLI may have been installed, or moved, since.
    @discardableResult
    func ready(for driver: any HarnessDriver) async -> RunnerServices {
        await ready { (try? driver.checkInstalled($0)) != nil }
    }

    @discardableResult
    func ready(isInstalled: (RunnerServices) -> Bool) async -> RunnerServices {
        await ready()
        if !isInstalled(self) { await replaceRememberedPATH() }
        return self
    }

    /// Reads the shell if children get a remembered `PATH`. True if they get the shell's now.
    @discardableResult
    func replaceRememberedPATH() async -> Bool {
        guard environment.source == .remembered else { return false }
        var fresh = await shellEnvironment.readShell()
        guard environment.source == .remembered else { return true }  // another call replaced it
        guard fresh.source == .shell else {
            environment.note += "; reading it again failed (\(fresh.note))"
            return false
        }
        fresh.note += "; until then as an earlier launch read it"
        use(fresh)
        return true
    }

    private func use(_ resolved: ResolvedEnvironment) {
        environment = resolved
        executable = CLIExecutable.locate(environment: resolved.values)
    }

    /// Kills leftovers from a crash (start time checked), then audits for leaks. Run once at launch.
    func reapAndAudit() async -> String {
        let result: String
        do {
            let reaped = try await supervisor.reapOnLaunch()
            let leaks = try await supervisor.audit()
            result = "Reaped \(reaped.killed.count), skipped \(reaped.skipped.count) stale, killed \(leaks.count) leaked"
        } catch {
            result = "Reap/audit failed: \(error)"
        }
        lastAudit = result
        lastAuditAt = Date()
        return result
    }

    /// Runs the audit now (debug view button).
    func auditNow() async -> String {
        do {
            let leaks = try await supervisor.audit()
            lastAudit = "Killed \(leaks.count) leaked"
        } catch {
            lastAudit = "Audit failed: \(error)"
        }
        lastAuditAt = Date()
        return lastAudit ?? ""
    }
}

/// A row that exists only while a reply streams in (headless). The CLI writes one JSONL line per content block,
/// in order (2.1.332: all together just after `message_stop`; cli-facts): a block whose line is in the file is
/// shown by the JSONL row and hidden here, and the message goes once all its blocks are written. So nothing renders twice, and nothing goes missing between
/// the thinking line and the text line (ADR 0005, read-model.md).
struct InFlightMessage: Identifiable, Equatable, Sendable {
    struct Block: Equatable, Sendable {
        var kind: String        // text, thinking, tool_use, …
        var text = ""
        var tool: String?
        var toolKind: ToolKind?
        var stopped = false
    }

    var id: String              // api message id
    /// Content blocks by their index in the message.
    var blocks: [Int: Block] = [:]
    var finished = false
    /// Lines of this message already in the JSONL (its first `persistedBlocks` blocks).
    var persistedBlocks = 0
    /// Set by the view: the transcript ends in an open tool run. Thinking and tool calls before the message's
    /// first text join that run when written, without a row of their own, so they aren't shown here either
    /// (showing them, then removing them, made the transcript shrink).
    var joinsOpenRun = false

    /// Blocks not yet in the JSONL, in order.
    var shown: [(index: Int, block: Block)] {
        let firstText = blocks.filter { $0.value.kind == "text" }.keys.min() ?? Int.max
        return blocks.filter { $0.key >= persistedBlocks && !(joinsOpenRun && $0.key < firstText) }
            .sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    var text: String { joined("text") }
    var thinking: String { joined("thinking") }
    var tools: [String] { blocks.sorted { $0.key < $1.key }.compactMap(\.value.tool) }

    /// The message ended (`message_stop`) and every block has its line in the file. Not before the end: between
    /// two blocks, all the blocks so far can be written while the next hasn't started.
    var isPersisted: Bool {
        guard finished, let last = blocks.keys.max() else { return false }
        return persistedBlocks > last && blocks.values.allSatisfy(\.stopped)
    }

    /// Nothing to show: no unwritten thinking, text or named tool call (not started yet, or all written).
    var isEmpty: Bool {
        shown.allSatisfy { b in
            switch b.block.kind {
            case "thinking": false
            case "text": b.block.text.isEmpty
            default: b.block.tool == nil
            }
        }
    }

    /// Only thinking and tool calls to show. Codex makes each call a message of its own: several in a row are one group, as they
    /// will be once written. Not a nested Session's call: its offer takes the place of that one message.
    var isOnlySteps: Bool { shown.allSatisfy { ["thinking", "tool_use"].contains($0.block.kind) && !NestedSessions.isStartTool($0.block.tool) } }

    /// This row with the steps of the message after it.
    func joined(with next: InFlightMessage) -> InFlightMessage {
        var joined = self
        let start = (blocks.keys.max() ?? -1) + 1
        for (i, step) in next.shown.enumerated() { joined.blocks[start + i] = step.block }
        joined.finished = finished && next.finished
        return joined
    }

    private func joined(_ kind: String) -> String {
        blocks.sorted { $0.key < $1.key }.filter { $0.value.kind == kind }.map(\.value.text).joined(separator: "\n\n")
    }
}

private extension ChatRunner {
    /// The Runner's own word: `SessionRuntime.state` follows it a moment later.
    var isTurnRunning: Bool { currentState == .running || currentState == .awaitingApproval }
}

private extension RunnerState {
    var isExited: Bool { if case .exited = self { true } else { false } }
}

/// The Runner of one Session behind the native composer, as the UI sees it: state, in-flight rows, pending approvals.
@MainActor @Observable
final class SessionRuntime {
    let sessionID: SessionID
    let cwd: URL
    let runner: any ChatRunner
    /// Claude Code's Runner, for what only it can do (its control channel); nil for another harness.
    var claude: HeadlessRunner? { runner as? HeadlessRunner }
    private(set) var state: RunnerState = .idle
    private(set) var inFlight: [InFlightMessage] = []
    /// Messages fully in the JSONL: late stream events for them must not bring an in-flight row back.
    @ObservationIgnored private var persistedIDs: Set<String> = []
    /// Lines in the file of the last few messages, streamed here yet or not: a line can be read before its stream events
    /// are handled (a busy main thread), and the reply then showed twice until its turn was over.
    @ObservationIgnored private var writtenLines: [String: Int] = [:]
    /// A prompt sent but not yet in the JSONL.
    struct PendingPrompt: Equatable {
        /// Counts up, so a row keeps its identity when an earlier one lands.
        var id: Int
        var text: String
        /// ADR 0170.
        var images: [ShownImage]
        /// Sent while a turn ran: Claude gets it between two steps, so what it writes until then comes first.
        var midTurn: Bool
        /// It has landed once the transcript has this many prompt rows.
        var landsAt: Int
    }
    /// Oldest first: several can wait while a turn runs.
    private(set) var pendingPrompts: [PendingPrompt] = []
    @ObservationIgnored private var pendingID = 0
    /// The oldest one's text.
    var pendingPrompt: String? { pendingPrompts.first?.text }
    private(set) var pendingRequests: [ToolPermissionRequest] = []
    /// What the agent asked without waiting for a result. It stays after the turn, until the user answers, skips it, writes
    /// something else or stops the turn (runners.md, "Harnesses behind the composer").
    private(set) var question: ToolPermissionRequest?
    /// The plan it proposed without waiting for the answer. It stays as a question does.
    private(set) var plan: ProposedPlan?

    /// What waits for the user.
    enum Waiting: Equatable, Identifiable {
        case request(ToolPermissionRequest)
        case plan(ProposedPlan)

        init(_ request: ToolPermissionRequest) { self = request.plan.map(Self.plan) ?? .request(request) }
        var isPlan: Bool { if case .plan = self { true } else { false } }
        var id: String { switch self { case .request(let r): r.requestID; case .plan(let p): p.id } }
    }
    /// The oldest one. A question goes before a plan: its answer may change the plan.
    var waiting: Waiting? { (pendingRequests.first ?? question).map(Waiting.init) ?? plan.map(Waiting.plan) }
    /// The proposed plan that waits for an answer, whether a request does or not.
    var proposedPlan: ProposedPlan? { pendingRequests.lazy.compactMap(\.plan).first ?? plan }
    /// It waits in a turn that is still going.
    var waitsMidTurn: Bool { !pendingRequests.isEmpty || question != nil && isTurnActive }
    private(set) var initInfo: SystemInit?
    /// The permission mode the CLI reports (`system/init`, `system/status`): `plan`, `default`, `auto`, … (ADR 0072).
    private(set) var permissionMode: String?
    private(set) var lastResult: TurnResult?
    private(set) var failure: String?
    /// The Remote Control link's latest state (`bridge_state`); nil while it's off or the process is gone.
    private(set) var bridge: BridgeState?
    /// Set when a turn ended and the user hasn't looked yet (Attention: done, not reviewed).
    var unreviewed = false

    /// What the running turn does now, from its last tool call ("Running the tests"): a nested Session's row (ADR 0205).
    private(set) var currentStep: String?
    /// The latest turn's `wrap_up` recap.
    private(set) var turnRecap: String?
    /// The user stopped the latest turn.
    private(set) var stoppedByUser = false

    /// The agent's commands that run on after their turn (ADR 0225).
    private(set) var runningCommands: [RunningCommand] = []
    /// Called with what the Session's goal does (ADR 0226), and with every state of the Runner's.
    @ObservationIgnored var onGoal: ((GoalEvent) -> Void)?
    @ObservationIgnored var onState: ((RunnerState) -> Void)?
    /// Called when one of those is over.
    @ObservationIgnored var onCommandEnded: ((RunningCommand, CommandEnd) -> Void)?
    @ObservationIgnored var onCommandStopped: ((String, Bool) -> Void)?

    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    /// Called when a turn is over and the Runner's state says so; true when the process ended with it.
    @ObservationIgnored var onSettled: ((_ exited: Bool) -> Void)?
    /// Called with each init event (the command registry learns the real built-in list from it).
    @ObservationIgnored var onInit: ((SystemInit) -> Void)?
    /// Called with each turn result (the app learns context windows per model from it).
    @ObservationIgnored var onResult: ((TurnResult) -> Void)?
    /// Called with the text of a `<synthetic>` assistant message: the CLI's own reply to a local command
    /// (`/usage`, `/context`, `/model`), which makes no API call.
    @ObservationIgnored var onSyntheticText: ((String) -> Void)?
    /// The harness wrote to the transcript file (only Runners that say so).
    @ObservationIgnored var onTranscriptWritten: (() -> Void)?
    /// The CLI said the Account isn't logged in (ADR 0109).
    @ObservationIgnored var onNotLoggedIn: (() -> Void)?
    /// Called with the plan's limits each time the harness reports them.
    @ObservationIgnored var onPlanLimits: ((PlanLimits) -> Void)?
    /// Called with each permission mode the CLI reports (ADR 0072).
    @ObservationIgnored var onPermissionMode: ((String) -> Void)?

    var capabilities: StrategyCapabilities { runner.capabilities }
    var isTurnActive: Bool { state == .running || state == .awaitingApproval }

    init(sessionID: SessionID, cwd: URL, runner: any ChatRunner) {
        self.sessionID = sessionID
        self.cwd = cwd
        self.runner = runner
        let states = runner.state
        tasks.append(Task { [weak self] in
            for await s in states { self?.apply(state: s) }
        })
        tasks.append(runner.observe { [weak self] in self?.apply(event: $0) })
    }

    func stopObserving() {
        tasks.forEach { $0.cancel() }
        publishTask?.cancel()
    }

    /// Their process is about to be stopped: the caller tells what became of them, and their ends that still come say nothing.
    func takeRunningCommands() -> [RunningCommand] {
        defer { runningCommands = [] }
        return runningCommands
    }

    // MARK: Intents

    func send(_ prompt: String, images: [PromptImage] = [], promptRows: Int) async {
        await send(prompt, images: images, shownAs: prompt, promptRows: promptRows)
    }

    /// `shown`: what the user sees as sent until its line lands; nil shows nothing (a note from the app, ADR 0205).
    func send(_ prompt: String, images: [PromptImage] = [], shownAs shown: String?, promptRows: Int) async {
        pendingID += 1
        let id = pendingID
        if !runner.isTurnRunning { pendingPrompts = [] }
        if let shown {
            (question, plan) = (nil, nil)
            pendingPrompts.append(PendingPrompt(id: id, text: shown, images: images.compactMap(ShownImage.pending), midTurn: runner.isTurnRunning,
                                                landsAt: max(promptRows, pendingPrompts.last?.landsAt ?? 0) + 1))
        }
        if !runner.isTurnRunning { (currentStep, turnRecap, stoppedByUser) = (nil, nil, false) }
        failure = nil
        do { try await runner.send(prompt, images: images) } catch {
            failure = "Couldn't send: \(error)"
            pendingPrompts.removeAll { $0.id == id }
        }
    }

    /// Starts something that isn't a message, between turns. `shown`: its line in the transcript; nil when it writes none.
    func perform(_ operation: AgentOperation, instructions: String, target: ReviewTarget?, shownAs shown: String?, promptRows: Int) async {
        pendingID += 1
        (question, plan) = (nil, nil)
        pendingPrompts = shown.map { [PendingPrompt(id: pendingID, text: $0, images: [], midTurn: false, landsAt: promptRows + 1)] } ?? []
        (currentStep, turnRecap, stoppedByUser, failure) = (nil, nil, false, nil)
        do { try await runner.perform(operation, instructions: instructions, target: target) } catch {
            failure = "Couldn't start it: \(error)"
            pendingPrompts = []
        }
    }

    /// Starts a goal's work; `shown`: the command, unless the transcript has it. Throws when it didn't start.
    func pursue(_ objective: String, resuming: Bool, shownAs shown: String?, promptRows: Int) async throws {
        pendingID += 1
        (question, plan) = (nil, nil)
        pendingPrompts = shown.map { [PendingPrompt(id: pendingID, text: $0, images: [], midTurn: false, landsAt: promptRows + 1)] } ?? []
        (currentStep, turnRecap, stoppedByUser, failure) = (nil, nil, false, nil)
        do { try await runner.pursue(objective, resuming: resuming) } catch {
            pendingPrompts = []
            throw error
        }
    }

    func interrupt() async {
        if runner.isTurnRunning { (stoppedByUser, question) = (true, nil) }
        do { try await runner.interrupt() } catch { failure = "Couldn't interrupt: \(error)" }
    }

    /// Takes the agent's question away: it's being answered, or skipped.
    func closeQuestion() { question = nil }

    /// Takes the plan away while its answer goes out. Returns it, if it was still there.
    func closePlan() -> ProposedPlan? {
        defer { plan = nil }
        return plan
    }
    /// Its answer couldn't go out.
    func reopen(_ plan: ProposedPlan) { if self.plan == nil { self.plan = plan } }

    func respond(_ request: ToolPermissionRequest, _ decision: PermissionDecision) async {
        do {
            try await runner.respond(to: request.requestID, with: decision)
            pendingRequests.removeAll { $0.requestID == request.requestID }
        } catch {
            failure = "Couldn't answer: \(error)"
        }
    }

    /// The waiting prompts and the replies streaming in, in the order their lines will have: nothing moves when they land.
    /// `openRun`: the transcript ends in a tool run, which thinking and tool calls join (`InFlightMessage.joinsOpenRun`).
    /// `starting`: the rows of prompts whose process is only starting; they go out after those sent. `display`: a prompt's text as shown.
    func liveRows(openRun: Bool, starting: [TailRow] = [], display: (String) -> String = { $0 }) -> [TailRow] {
        var messages: [InFlightMessage] = []
        for var m in inFlight {
            m.joinsOpenRun = openRun
            if m.isEmpty { continue }
            if let last = messages.last, last.isOnlySteps, m.isOnlySteps { messages[messages.count - 1] = last.joined(with: m) } else { messages.append(m) }
        }
        let replies = messages.map(TailRow.message)
        guard !pendingPrompts.isEmpty else { return starting + replies }
        func rows(midTurn: Bool) -> [TailRow] {
            pendingPrompts.filter { $0.midTurn == midTurn }.map { .prompt(display($0.text), images: $0.images, waiting: $0.id) }
        }
        return rows(midTurn: false) + replies + rows(midTurn: true) + starting
    }

    // MARK: Reconciling with the JSONL

    /// Hides the blocks of in-flight messages whose lines are in the transcript, drops messages that are fully
    /// there, and the pending prompt once a new prompt row appeared. Called whenever the transcript changes.
    /// `lines`: lines read per message id (`TranscriptOutlineBuilder.recentMessageLines`); a message with a row
    /// but no count (an older caller) counts as fully written.
    func reconcile(with rows: [TranscriptRow], lines: [String: Int] = [:]) {
        publishHeldBack()
        if !lines.isEmpty { writtenLines = lines }
        var promptCount = 0
        var rowMessages = Set<String>()
        for row in rows {
            switch row {
            case .assistantMessage(let id, _): rowMessages.insert(id)
            case .prompt, .shell: promptCount += 1
            default: break
            }
        }
        for i in inFlight.indices {
            let id = inFlight[i].id
            if let n = lines[id] {
                if inFlight[i].persistedBlocks != n { inFlight[i].persistedBlocks = n }
            } else if rowMessages.contains(id) {
                inFlight[i].persistedBlocks = Int.max
            }
        }
        dropDone()
        if pendingPrompts.contains(where: { promptCount >= $0.landsAt }) { pendingPrompts.removeAll { promptCount >= $0.landsAt } }
    }

    /// Drops messages that are fully in the file. Also run on stream events: a block's line can land before the
    /// stream says the block ended.
    private func dropDone() {
        // A later message in the file means the earlier ones are complete, even if a block never got a line.
        let lastWritten = inFlight.lastIndex { $0.persistedBlocks > 0 }
        var kept: [InFlightMessage] = []
        for (i, m) in inFlight.enumerated() {
            let done = m.persistedBlocks == Int.max || m.isPersisted || (m.finished && m.isEmpty)
                || (lastWritten.map { i < $0 } ?? false)
            if done { persistedIDs.insert(m.id) } else { kept.append(m) }
        }
        if kept != inFlight { inFlight = kept }
    }

    // MARK: Events

    private func apply(state s: RunnerState) {
        let wasActive = isTurnActive
        state = s
        onState?(s)
        if wasActive, !isTurnActive { unreviewed = true; currentStep = nil }
        if case .exited = s {
            if let f = runner.failureText { failure = f }
            pendingRequests = []
            bridge = nil
            permissionMode = nil
        }
        if wasActive, !isTurnActive { onSettled?(s.isExited) }
    }

    /// Reads a tool call for the current step and the recap.
    private func note(_ calls: [LiveToolCall]) {
        for c in calls {
            if NextSteps.isNextStepTool(c.name) { turnRecap = NextSteps.head(input: c.input).recap; continue }
            if let what = c.input["description"]?.stringValue, !what.isEmpty {
                currentStep = ActivityPhrase.forms(what)?.running ?? what
            } else {
                currentStep = ToolRunSummary.text(for: [ToolStep(name: c.name, toolKind: c.kind, callOffset: 0)])
            }
        }
    }

    private func apply(event e: RunnerEvent) {
        switch e {
        case .reply(let id, let change):
            var msg = current.first { $0.id == id } ?? InFlightMessage(id: id, persistedBlocks: writtenLines[id] ?? 0)
            var isDelta = false
            switch change {
            case .blockStarted(let i, let kind): msg.blocks[i] = .init(kind: kind)
            case .text(let i, let t):
                msg.blocks[i, default: .init(kind: "text")].text += t
                isDelta = true
            case .thinking(let i, let t, let narrates):
                var block = msg.blocks[i, default: .init(kind: "thinking")]
                // Narration streams as thinking with text: it's the agent's text (cli-facts.md, "Narration").
                if narrates { block.kind = "text" }
                block.text += t
                msg.blocks[i] = block
                isDelta = true
            case .blockEnded(let i): msg.blocks[i]?.stopped = true
            case .ended: msg.finished = true
            }
            if isDelta, current.contains(where: { $0.id == id }) {
                holdBack(msg)
            } else {
                publishHeldBack()
                upsert(msg)
            }
        case .toolCalls(let id, let calls):
            publishHeldBack()
            note(calls)
            guard var msg = inFlight.first(where: { $0.id == id }) else { return }
            // Tool names: the stream's block start doesn't carry them.
            for call in calls {
                guard let i = msg.blocks.keys.sorted().first(where: { msg.blocks[$0]?.kind == "tool_use" && msg.blocks[$0]?.tool == nil })
                else { continue }
                msg.blocks[i]?.tool = call.name
                msg.blocks[i]?.toolKind = call.kind
            }
            upsert(msg)
        case .request(let tool):
            // An approval's reason is the text streamed before it (`TranscriptView.reason(for:)`): whole, not held back.
            publishHeldBack()
            if !pendingRequests.contains(where: { $0.requestID == tool.requestID }) { pendingRequests.append(tool) }
        case .question(let asked):
            publishHeldBack()
            question = asked
        case .planProposed(let proposed):
            publishHeldBack()
            plan = proposed
        case .requestWithdrawn(let id):
            // Answered elsewhere (claude.ai or the phone), or its turn is over: the approval card goes away.
            pendingRequests.removeAll { $0.requestID == id }
        case .turnEnded(let r):
            publishHeldBack()
            lastResult = r
            onResult?(r)
            for i in inFlight.indices {
                inFlight[i].finished = true
                for k in inFlight[i].blocks.keys { inFlight[i].blocks[k]?.stopped = true }
            }
            dropDone()
            dropUnwritten(Set(inFlight.map(\.id)))
            joinPending()
        case .failed(let text):
            failure = text
        case .runningCommands(let commands):
            // Not after their process is gone: the list may still name one that `takeRunningCommands` took.
            runningCommands = runner.isProcessRunning ? commands : []
        case .commandEnded(let id, let end):
            if let i = runningCommands.firstIndex(where: { $0.id == id }) { onCommandEnded?(runningCommands.remove(at: i), end) }
        case .commandStopped(let id, let stopped): onCommandStopped?(id, stopped)
        case .goal(let event): onGoal?(event)
        case .planLimits(let limits): onPlanLimits?(limits)
        case .notLoggedIn: onNotLoggedIn?()
        case .transcriptWritten:
            onTranscriptWritten?()
        case .claude(let event):
            apply(claude: event)
        }
    }

    /// What only Claude Code's stream has.
    private func apply(claude event: HeadlessEvent) {
        switch event {
        case .initialized(let info):
            initInfo = info
            if let mode = info.permissionMode { permissionMode = mode; onPermissionMode?(mode) }
            onInit?(info)
        case .status(let status):
            if let mode = status.permissionMode { permissionMode = mode; onPermissionMode?(mode) }
        case .assistant(let m):
            publishHeldBack()
            if m.error == "authentication_failed" { onNotLoggedIn?() }
            if m.message["model"]?.stringValue == "<synthetic>" {
                let text = m.contentBlocks.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
                if !text.isEmpty { onSyntheticText?(text) }
            }
        case .controlRequest:
            publishHeldBack()
        case .bridgeState(let b):
            bridge = b
        default:
            break
        }
    }

    /// The messages a turn didn't get start the next one together: the CLI writes them as one prompt, a line each
    /// (cli-facts, "Messages sent during a turn"). Shown as one from the turn's end, so the prompt's row changes nothing.
    private func joinPending() {
        guard pendingPrompts.count > 1, var joined = pendingPrompts.first else { return }
        joined.text = pendingPrompts.map(\.text).joined(separator: "\n")
        joined.images = pendingPrompts.flatMap(\.images)
        pendingPrompts = [joined]
    }

    /// A reply the turn ended in the middle of (the user stopped it) is never written to the JSONL, so its row
    /// would stay. Its lines land within ~20 ms of the turn's end when they come at all (cli-facts, "Persistence
    /// timing"); what's still unwritten after a grace is dropped: the transcript is the Read model.
    private func dropUnwritten(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.unwrittenGrace ?? .seconds(2))
            guard let self else { return }
            self.publishHeldBack()
            let kept = self.inFlight.filter { !ids.contains($0.id) }
            if kept != self.inFlight {
                for m in self.inFlight where ids.contains(m.id) { self.persistedIDs.insert(m.id) }
                self.inFlight = kept
            }
        }
    }

    @ObservationIgnored var unwrittenGrace: Duration = .seconds(2)

    /// Drops in-flight rows (a rewind: the process that streamed them is gone, and so is their branch).
    func clearInFlight() {
        heldBack = nil
        publishTask?.cancel()
        publishTask = nil
        inFlight = []
        pendingPrompts = []
        plan = nil  // of a turn the rewind may take away
    }

    // MARK: Pacing (ADR 0163)

    /// Text and thinking deltas reach `inFlight` at most this often: the first after a quiet stretch at once, the ones
    /// after it together. Every update of a streaming row re-parses, rebuilds, measures and redraws it; the CLI sends a
    /// delta every ~35 ms, and the fade (ADR 0138) paces each batch over the time to the next.
    @ObservationIgnored var publishInterval: Duration = .milliseconds(100)
    /// The in-flight rows with deltas not published yet.
    @ObservationIgnored private var heldBack: [InFlightMessage]?
    @ObservationIgnored private var lastPublished: ContinuousClock.Instant?
    @ObservationIgnored private var publishTask: Task<Void, Never>?

    /// The newest in-flight rows, published or not.
    private var current: [InFlightMessage] { heldBack ?? inFlight }

    private func holdBack(_ msg: InFlightMessage) {
        var rows = current
        guard let i = rows.firstIndex(where: { $0.id == msg.id }) else { return }
        rows[i] = msg
        let now = ContinuousClock.now
        if let last = lastPublished, now - last < publishInterval {
            heldBack = rows
            guard publishTask == nil else { return }
            let wait = publishInterval - (now - last)
            publishTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled else { return }
                self?.publishHeldBack()
            }
        } else {
            publishTask?.cancel()
            publishTask = nil
            heldBack = nil
            lastPublished = now
            inFlight = rows
        }
    }

    /// Publishes the deltas held back: before anything else reads or changes the in-flight rows.
    private func publishHeldBack() {
        publishTask?.cancel()
        publishTask = nil
        guard let rows = heldBack else { return }
        heldBack = nil
        lastPublished = .now
        if rows != inFlight { inFlight = rows }
    }

    private func upsert(_ msg: InFlightMessage) {
        guard !persistedIDs.contains(msg.id) else { return }
        if let i = inFlight.firstIndex(where: { $0.id == msg.id }) { inFlight[i] = msg } else { inFlight.append(msg) }
        if msg.isPersisted || (msg.finished && msg.isEmpty) { dropDone() }
    }
}
