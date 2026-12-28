import AppCore
import Foundation
import Processes
import Synchronization

/// Resumes a continuation once; later calls are ignored.
final class ResumeOnce: Sendable {
    private let continuation: Mutex<CheckedContinuation<Void, Never>?>
    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = Mutex(continuation) }
    func resume() { continuation.withLock { c in defer { c = nil }; return c }?.resume() }
}

/// Headless Strategy, the default (ADR 0027): `claude -p` with stream-json behind the native composer.
/// Stream events become ephemeral in-flight rows, replaced by the JSONL entry with the same `uuid`.
///
/// One process serves many turns with stdin left open. Approvals, questions and plans arrive as
/// `control_request`s and are answered with `respond(to:with:)`; interrupts are the `interrupt` control
/// message, never SIGINT (ADR 0028).
///
/// `RunnerState` is derived from the stream: `running` from `send` (or any turn output) until `result`;
/// `awaitingApproval` while a `can_use_tool` request is pending; `idle` after `result`; `exited` when the
/// process ends.
@MainActor
public final class HeadlessRunner: SessionRunner {
    public let capabilities: StrategyCapabilities = [.streamingDeltas, .nativeApprovals, .nativeComposer, .remoteControl, .appTools, .imageInput]

    /// State changes, deduplicated. One consumer.
    public let state: AsyncStream<RunnerState>
    /// Every decoded stdout line, in order. One consumer (the in-flight rows, step 11).
    public let events: AsyncStream<HeadlessEvent>

    public private(set) var currentState: RunnerState = .exited(status: nil)
    public private(set) var lastActivity: ContinuousClock.Instant
    public private(set) var sessionID: SessionID?
    /// The latest `system/init` (headless slash commands, model, cwd, CLI version).
    public private(set) var initInfo: SystemInit?
    /// `can_use_tool` requests waiting for `respond(to:with:)`, oldest first.
    public private(set) var pendingRequests: [ToolPermissionRequest] = []
    /// Why the last process ended unexpectedly (for example the hidden flag being rejected). Set before
    /// `state` reports `exited`. Cleared by `start`.
    public private(set) var failure: HeadlessFailure?
    /// Extra flags for each spawn, asked for again on every start (per-Session MCP can change between
    /// starts). Appended after the fixed flags.
    public var launchArguments: @MainActor (SessionID) -> [String] = { _ in [] }
    /// The App tools this process is served (ADR 0142), asked for on every start like `launchArguments`. Their
    /// declaration and allow rules are in the launch arguments; the Runner answers their `mcp_message`s.
    public var appTools: @MainActor (SessionID) -> AppToolRegistry = { _ in AppToolRegistry(servers: []) }
    private var servedTools = AppToolRegistry(servers: [])

    private let stateContinuation: AsyncStream<RunnerState>.Continuation
    private let eventContinuation: AsyncStream<HeadlessEvent>.Continuation
    private let launcher: any HeadlessLaunching
    private let lock: any SessionLocking
    private let now: @Sendable () -> ContinuousClock.Instant
    private let makeRequestID: @Sendable () -> String
    private let stdinCloseGrace: Duration

    private var connection: (any HeadlessConnection)?
    /// Control requests waiting for their `control_response`, by request ID.
    private var controlWaiters: [String: (subtype: String, continuation: CheckedContinuation<JSONValue, Error>)] = [:]
    /// App tool calls not answered yet, by JSON-RPC ID: cancelled when the CLI gives up on one or the process ends.
    private var openToolCalls: [String: Task<Void, Never>] = [:]
    private var lease: SessionLease?
    private var launch: SessionLaunch?
    private var sentPrompt = false
    private var sawOutput = false
    private var shuttingDown = false
    private var readTask: Task<Void, Never>?
    /// The goal being worked on: one long turn, in which a small model judges each reply (cli-facts, "Goals").
    private var goal: Goal?
    private var isClearingStoredGoal = false
    private var storedGoalWaiter: ResumeOnce?
    private struct Goal {
        var objective: String
        var idleTurns = 0, usedTool = false
        var halt: GoalEnd?
        /// `/goal clear` is out: the CLI keeps a stopped goal, and the next message would set it off again. Its own turn
        /// isn't one to the app.
        var isClearing = false
        /// The goal's result, held until the clearing's came.
        var result: TurnResult?
    }
    /// Increments per spawn so a late exit of an old process can't touch the new one.
    private var generation = 0

    public init(launcher: any HeadlessLaunching, lock: any SessionLocking,
                now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
                makeRequestID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
                stdinCloseGrace: Duration = .seconds(2)) {
        self.launcher = launcher
        self.lock = lock
        self.now = now
        self.makeRequestID = makeRequestID
        self.stdinCloseGrace = stdinCloseGrace
        lastActivity = now()
        (state, stateContinuation) = AsyncStream.makeStream(of: RunnerState.self)
        (events, eventContinuation) = AsyncStream.makeStream(of: HeadlessEvent.self)
    }

    isolated deinit {
        readTask?.cancel()
        stateContinuation.finish()
        eventContinuation.finish()
    }

    /// What to pass to `start` to continue this Session after the process ended: `--resume` once a prompt
    /// was sent (the JSONL exists), otherwise the original launch (a `--session-id` with no JSONL yet).
    public var nextLaunch: SessionLaunch? {
        guard let launch else { return nil }
        if sentPrompt {
            switch launch {
            case .new(let id), .fork(let id, _, _), .rewind(let id, _): return .resume(id)  // the JSONL exists now
            case .resume: break
            }
        }
        return launch
    }

    public var isProcessRunning: Bool { connection != nil }
    /// The app stopped the process itself (or is stopping it).
    public var wasShutDown: Bool { shuttingDown }
    public var isStopping: Bool { connection != nil && shuttingDown }

    // MARK: - SessionRunner

    public func start(_ launch: SessionLaunch, cwd: URL) async throws {
        let session = launch.sessionID
        guard connection == nil else { throw RunnerError.alreadyRunning(sessionID ?? session) }
        let lease: SessionLease
        switch try lock.acquire(session) {
        case .acquired(let l): lease = l
        case .viewOnly(let reason): throw RunnerError.sessionLocked(session, reason)
        }
        let connection: any HeadlessConnection
        do {
            connection = try await launcher.launch(HeadlessCommand(launch: launch, cwd: cwd,
                                                                   extraArguments: launchArguments(launch.sessionID)))
        } catch {
            lease.release()
            throw error
        }
        servedTools = appTools(launch.sessionID)
        generation += 1
        self.connection = connection
        self.lease = lease
        self.launch = launch
        if case .resume = launch { sentPrompt = true }
        sessionID = session
        failure = nil
        sawOutput = false
        shuttingDown = false
        pendingRequests = []
        touch()
        setState(.idle)
        let generation = generation
        readTask = Task { [weak self] in
            for await line in connection.stdoutLines {
                self?.receive(line, generation: generation)
            }
            let exit = await connection.waitForExit()
            self?.processExited(exit, generation: generation)
        }
    }

    /// Sends a prompt: `{"type":"user","message":{"role":"user","content":"…"}}`, or with images a block array,
    /// the images first (cli-facts, "Images in prompts").
    public func send(_ prompt: String) async throws {
        try await send(prompt, images: [])
    }

    public func send(_ prompt: String, images: [PromptImage]) async throws {
        try await write(.userMessage(prompt, images: images))
        sentPrompt = true
        goal?.idleTurns = 0
        if currentState == .idle { setState(.running) }
    }

    /// Its own commands, sent as a message.
    public func perform(_ operation: AgentOperation, instructions: String, target: ReviewTarget?) async throws {
        let command = switch operation { case .compact: "/compact"; case .review: "/review" }
        try await send(instructions.isEmpty ? command : command + " " + instructions)
    }

    /// Answers a pending `can_use_tool` request (approval, AskUserQuestion, ExitPlanMode).
    public func respond(to requestID: String, with decision: PermissionDecision) async throws {
        guard pendingRequests.contains(where: { $0.requestID == requestID }) else {
            throw RunnerError.unknownRequest(requestID)
        }
        try await write(.permissionResponse(requestID: requestID, decision))
        pendingRequests.removeAll { $0.requestID == requestID }
        if pendingRequests.isEmpty, currentState == .awaitingApproval { setState(.running) }
    }

    /// Sends a control request and waits for its `control_response` (at most `timeout`). Throws
    /// `RunnerError.controlFailed` with the CLI's error, or on timeout or exit.
    public func request(_ subtype: String, _ fields: [String: JSONValue] = [:], timeout: Duration = .seconds(15)) async throws -> JSONValue {
        let id = makeRequestID()
        try await write(.control(requestID: id, subtype: subtype, fields: fields))
        return try await withCheckedThrowingContinuation { continuation in
            controlWaiters[id] = (subtype, continuation)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                self?.failControl(id, "no answer within \(timeout)")
            }
        }
    }

    /// `set_model`: switches the model for this Session's process (verified, cli-facts).
    public func setModel(_ model: String) async throws {
        _ = try await request("set_model", ["model": .string(model)])
    }

    /// `set_permission_mode` (probed 2026-11-29, cli-facts "Plan mode and review comments"): `plan`, `default`,
    /// `acceptEdits`, `auto`, … The CLI confirms with `system/status` `permissionMode`.
    public func setPermissionMode(_ mode: String) async throws {
        _ = try await request("set_permission_mode", ["mode": .string(mode)])
    }

    /// `apply_flag_settings` with `effortLevel` (probed 2026-12-02, cli-facts "Effort"): the running process's
    /// effort, session-scoped (the flag settings layer; nothing is written). `max` is session-only in the CLI.
    public func setEffort(_ level: String) async throws {
        _ = try await request("apply_flag_settings", ["settings": ["effortLevel": .string(level)]])
    }

    /// `rename_session` with `source: "host"` (probed 2026-11-29, cli-facts "Side questions"): the CLI writes the
    /// title as `custom-title` and `agent-name` lines. Side chats get "btw: <question>" this way (ADR 0074).
    public func renameSession(_ title: String) async throws {
        _ = try await request("rename_session", ["title": .string(title), "source": .string("host")])
    }

    /// `remote_control` (hidden; probed 2026-11-28, cli-facts "Remote Control"): turns Remote Control on or off
    /// for this process. On returns the claude.ai link; the link's state then arrives as `bridgeState` events.
    @discardableResult
    public func setRemoteControl(_ enabled: Bool) async throws -> RemoteControlLink? {
        let reply = try await request("remote_control", ["enabled": .bool(enabled)], timeout: .seconds(30))
        return enabled ? RemoteControlLink(reply) : nil
    }

    /// `get_context_usage`: the CLI's own breakdown of the context (verified, cli-facts).
    public func contextUsage() async throws -> JSONValue {
        try await request("get_context_usage")
    }

    /// `initialize` without fields for the Account's model list, and `get_settings` for the settings' model (probed
    /// 2026-12-18, cli-facts "Model list"): no model call; `initialize` is accepted after a prompt and more than
    /// once, and the declared SDK servers stay connected.
    public func modelCatalog() async throws -> ModelCatalog? {
        let list = try await request("initialize")
        return ModelCatalog(initializeResponse: list, settings: try? await request("get_settings"))
    }

    private func finishControl(_ id: String, _ result: Result<JSONValue, Error>) {
        guard let waiter = controlWaiters.removeValue(forKey: id) else { return }
        waiter.continuation.resume(with: result)
    }

    private func failControl(_ id: String, _ reason: String) {
        let subtype = controlWaiters[id]?.subtype ?? id
        finishControl(id, .failure(RunnerError.controlFailed(subtype, reason)))
    }

    /// The `interrupt` control message. The turn ends with a `result`; the process stays alive.
    public func interrupt() async throws {
        try await write(.interrupt(requestID: makeRequestID()))
        try await haltGoal()
    }

    // MARK: - Goals (ADR 0226)

    /// There's no resuming in the CLI: the goal is set again, and its own count starts over.
    public func pursue(_ objective: String, resuming: Bool) async throws {
        guard currentState == .idle, goal == nil else { throw RunnerError.sessionBusy }
        goal = Goal(objective: objective)
        do { try await send("/goal " + objective) } catch {
            goal = nil
            throw error
        }
        eventContinuation.yield(.goal(.turn(note: nil)))
    }

    /// Sent in the middle of a turn, the clearing waits for the reply to end, and no other follows.
    public func haltGoal() async throws { try await halt(.stopped) }

    private func halt(_ end: GoalEnd) async throws {
        guard goal != nil else { return }
        if goal?.halt == nil { goal?.halt = end }
        guard goal?.isClearing == false else { return }
        goal?.isClearing = true
        try await write(.userMessage("/goal clear", images: []))
    }

    /// A resumed Session gets back the goal its last process left active, and the first message would set it off: call this
    /// before that. Costs no model call. Returns once it's gone, or the process is.
    public func clearStoredGoal() async throws {
        guard currentState == .idle, goal == nil, !isClearingStoredGoal else { return }
        isClearingStoredGoal = true
        do { try await write(.userMessage("/goal clear", images: [])) } catch {
            isClearingStoredGoal = false
            throw error
        }
        guard isClearingStoredGoal else { return }
        let generation = generation
        await withCheckedContinuation { continuation in
            storedGoalWaiter = ResumeOnce(continuation)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                if let self, self.generation == generation { self.storedGoalCleared() }
            }
        }
    }

    private func storedGoalCleared() {
        isClearingStoredGoal = false
        storedGoalWaiter?.resume()
        storedGoalWaiter = nil
    }

    /// Whether the app hears of this event: nothing of a clearing's own turn.
    private func passes(_ event: HeadlessEvent) -> Bool {
        // The CLI waits for its answers: at a start, until it has reached the app's MCP servers.
        switch event {
        case .controlRequest, .controlResponse, .controlCancel: return true
        default: break
        }
        if isClearingStoredGoal {
            if case .result = event { storedGoalCleared() }
            return false
        }
        guard var goal else { return true }
        if goal.result != nil {  // the clearing's own turn
            guard case .result = event else { return false }
            finishGoal(goal)
            return false
        }
        switch event {
        case .assistant(let m) where m.contentBlocks.contains { $0["type"]?.stringValue == "tool_use" }:
            self.goal?.usedTool = true
        case .user(let m):
            guard let note = GoalFeedback.reason(m.contentBlocks.compactMap { $0["text"]?.stringValue }.joined(), objective: goal.objective) else { break }
            goal.idleTurns = goal.usedTool ? 0 : goal.idleTurns + 1
            goal.usedTool = false
            self.goal = goal
            eventContinuation.yield(.goal(.turn(note: note)))
            if goal.idleTurns >= GoalEnd.idleTurnLimit { Task { [weak self] in try? await self?.halt(.noProgress) } }
        case .unsupported(_, let line) where line.contains("\"stop-hook-block-cap\""):
            if goal.halt == nil { self.goal?.halt = .noProgress }  // the CLI's own limit, which leaves the goal set
        case .result(let r):
            goal.result = r
            if goal.halt == nil { goal.halt = r.isError ? .failed(r.result) : .met }
            self.goal = goal
            if goal.halt == .met {
                finishGoal(goal)
            } else if !goal.isClearing {
                Task { [weak self] in
                    do { try await self?.halt(.stopped) } catch { if let g = self?.goal { self?.finishGoal(g) } }
                }
            }
            return false
        default: break
        }
        return true
    }

    private func finishGoal(_ goal: Goal) {
        self.goal = nil
        eventContinuation.yield(.goal(.halted(goal.halt ?? .stopped)))
        if let result = goal.result { eventContinuation.yield(.result(result)) }
        pendingRequests = []
        setState(.idle)
    }

    /// Closes stdin (the CLI exits once stdin closes), waits `stdinCloseGrace`, then stops the process
    /// group (SIGTERM → SIGKILL). Releases the Session lock after the exit is confirmed.
    public func shutdown() async {
        guard let connection else { return }
        shuttingDown = true
        // This process's: another may have started by the time a second caller goes on.
        let generation = generation, reading = readTask
        await connection.closeInput()
        // Give the CLI `stdinCloseGrace` to exit on its own (a task group would wait for the slower child).
        let grace = stdinCloseGrace
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(continuation)
            Task { _ = await connection.waitForExit(); once.resume() }
            Task { try? await Task.sleep(for: grace); once.resume() }
        }
        // Then stop the group: SIGTERM → SIGKILL if still running; after a clean exit this stops anything
        // left in the group and confirms the Ledger cleanup.
        await connection.terminate()
        let exit = await connection.waitForExit()
        await reading?.value
        processExited(exit, generation: generation)
    }

    // MARK: - Stream

    private func write(_ input: HeadlessInput) async throws {
        guard let connection else { throw RunnerError.notRunning(failure) }
        try await connection.write(try input.encodedLine())
        touch()
    }

    /// Writes the app's own answer to a control request, in order with everything else written.
    private func answer(_ id: String, _ input: HeadlessInput) {
        Task { @MainActor [weak self] in try? await self?.write(input) }
    }

    private func receive(_ line: String, generation: Int) {
        guard generation == self.generation, !line.isEmpty else { return }
        sawOutput = true
        touch()
        let event = HeadlessEvent(line: line)
        guard passes(event) else { return }
        apply(event)
        eventContinuation.yield(event)
    }

    private func apply(_ event: HeadlessEvent) {
        switch event {
        case .initialized(let info):
            initInfo = info
            markTurnActivity()
        case .status, .streamEvent, .assistant, .user:
            markTurnActivity()
        case .controlRequest(let request):
            switch request.body {
            case .canUseTool(let permission):
                // An automatic App tool is allowed by rule; should the CLI still ask, the answer is the same.
                if servedTools.isAutomatic(permission.toolName) {
                    answer(request.requestID, .permissionResponse(requestID: request.requestID, .allow(permission)))
                    return
                }
                pendingRequests.append(permission)
                setState(.awaitingApproval)
            case .other(subtype: "mcp_message", let body):
                // Answered when the tool is done: one may ask something first (`get_status`, ADR 0178).
                let tools = servedTools, id = request.requestID
                let server = body["server_name"]?.stringValue ?? "", message = body["message"] ?? .null
                // The CLI stopped waiting for a call (the turn was stopped, or a limit): its handler hears of it.
                if message["method"]?.stringValue == "notifications/cancelled", let call = message["params"]?["requestId"] {
                    openToolCalls.removeValue(forKey: Self.callKey(server, call))?.cancel()
                }
                let key = message["method"]?.stringValue == "tools/call" ? message["id"].map { Self.callKey(server, $0) } : nil
                let task = Task { [weak self] in
                    let reply = await tools.respond(server: server, message: message)
                    if let key { self?.openToolCalls[key] = nil }
                    self?.answer(id, .controlSuccess(requestID: id, response: ["mcp_response": reply]))
                }
                if let key { openToolCalls[key] = task }
            case .other:
                break
            }
        case .result:
            pendingRequests = []
            setState(.idle)
        case .controlResponse(let r):
            if let id = r.requestID {
                if r.subtype == "error" {
                    failControl(id, r.error ?? "error")
                } else {
                    finishControl(id, .success(r.response ?? .null))
                }
            }
        case .controlCancel(let id):
            pendingRequests.removeAll { $0.requestID == id }
            if pendingRequests.isEmpty, currentState == .awaitingApproval { setState(.running) }
        case .rateLimit, .permissionDenied, .bridgeState, .goal, .unsupported:
            break
        }
    }

    private static func callKey(_ server: String, _ id: JSONValue) -> String { "\(server)|\(id)" }

    /// Output of a turn while idle means a turn is running (for example a queued prompt).
    private func markTurnActivity() {
        if currentState == .idle { setState(.running) }
    }

    private func processExited(_ exit: HeadlessExit, generation: Int) {
        guard generation == self.generation, connection != nil else { return }
        // A process we stopped before it said anything isn't a failure, unless it rejected a flag.
        failure = HeadlessFailure.classify(exit, sawOutput: sawOutput)
        if shuttingDown, case .exitedBeforeOutput = failure { failure = nil }
        if failure == nil, !shuttingDown, currentState == .running || currentState == .awaitingApproval {
            failure = .exitedDuringTurn(status: exit.status, stderr: exit.stderr)
        }
        connection = nil
        readTask = nil
        for id in Array(controlWaiters.keys) { failControl(id, "the process exited") }
        for call in openToolCalls.values { call.cancel() }
        openToolCalls = [:]
        lease?.release()
        lease = nil
        pendingRequests = []
        storedGoalCleared()
        if goal != nil {
            goal = nil
            eventContinuation.yield(.goal(.halted(.processEnded)))
        }
        touch()
        let code: Int32? = if case .exited(let c) = exit.status { c } else { nil }
        setState(.exited(status: code))
    }

    private func setState(_ new: RunnerState) {
        guard new != currentState else { return }
        currentState = new
        stateContinuation.yield(new)
    }

    private func touch() { lastActivity = now() }
}
