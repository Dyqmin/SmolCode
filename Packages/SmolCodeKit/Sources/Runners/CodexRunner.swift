import AppCore
import Foundation

/// Runs a Codex Session through `codex app-server`: JSON-RPC, one message per line over stdio, one process per Session
/// (ADR 0213; codex-facts.md).
///
/// Codex picks the thread's ID, so a new Session runs under an ID of the app's (`SessionLaunch.new`) and learns
/// `threadID` and `transcript` from the answer to `thread/start`.
@MainActor
public final class CodexRunner: ChatRunner {
    public let capabilities: StrategyCapabilities = [.streamingDeltas, .nativeApprovals, .nativeComposer, .appTools, .imageInput]
    public let state: AsyncStream<RunnerState>
    public private(set) var currentState: RunnerState = .exited(status: nil)
    public private(set) var lastActivity: ContinuousClock.Instant = .now
    public private(set) var sessionID: SessionID?
    public private(set) var failureText: String?
    public private(set) var wasShutDown = false
    public var isProcessRunning: Bool { connection != nil }
    public var isStopping: Bool { connection != nil && wasShutDown }

    /// Codex's ID for the conversation, once it's known. Nil again when the process ends before anything was said: Codex can't resume such a
    /// thread (codex-facts), so the next start makes a new one.
    public private(set) var threadID: String?
    /// The thread's rollout file. It appears with the first prompt.
    public private(set) var transcript: URL?
    /// The thread is new and no turn has begun in it.
    private var isThreadUnused = false

    /// What the next turn runs with, asked at each start and turn.
    public var turnSettings: @MainActor () -> CodexTurnSettings = { CodexTurnSettings() }

    /// Plan mode stays with the thread, also across processes and a revert, until a turn says otherwise (codex-facts).
    private var threadPlans = false
    /// The thread's own model and effort: naming a mode takes a model, also when none was picked.
    private var threadModel: (id: String?, effort: String?) = (nil, nil)
    /// The running turn plans. It can't be changed any more.
    private var turnPlans = false
    /// The plan proposed in this turn.
    private var proposedPlan: ProposedPlan?

    /// What the app applies to the thread's MCP servers, asked at every start (ADR 0229).
    public var connectorRules: () -> CodexConnectorRules = { CodexConnectorRules() }
    var connectorStartup = CodexConnectorStartup()
    /// The App tools, asked at each start (ADR 0215). Codex keeps a thread's tools as they were when it began; a call to
    /// one that isn't served any more is refused.
    public var appTools: @MainActor () -> AppToolRegistry = { AppToolRegistry(servers: []) }
    private var servedTools = AppToolRegistry(servers: [])
    /// The file of the skill a message asks for with `$name`, so that of two with the same name Codex takes that one.
    public var skillFile: @MainActor (String) -> URL? = { _ in nil }
    /// Codex saw a skill change.
    public var skillsChanged: @MainActor () -> Void = {}
    /// App tool calls being answered, by item.
    private var toolCalls: [String: Task<Void, Never>] = [:]

    private let launcher: any CodexLaunching
    private let lock: any SessionLocking
    private let stateContinuation: AsyncStream<RunnerState>.Continuation
    private let events: AsyncStream<RunnerEvent>
    private let eventContinuation: AsyncStream<RunnerEvent>.Continuation
    private let closeGrace: Duration
    private let stopGrace: Duration

    private var rpc: CodexRPC?
    private var connection: (any HeadlessConnection)? { rpc?.connection }
    private var lease: SessionLease?
    private var readTask: Task<Void, Never>?
    /// Increments per spawn, so a late exit of an old process can't touch the new one.
    private var generation = 0
    /// Sends go out one after another: the second needs the turn the first one started.
    private var lastSend: Task<Void, any Error>?

    // The turn. `turn/started`, `turn/completed` and the answer to `turn/start` come in any order.
    private var turnID: String?
    private var finishedTurns: Set<String> = []
    private var stopWanted = false
    /// The turn is a compaction or a review: it takes no messages.
    private var operation: AgentOperation?
    /// The reviewer's own turn inside a review, by which it's stopped.
    private var reviewerTurn: String?
    /// Messages that can't join the turn.
    private var turnWaiters: [CheckedContinuation<Void, Never>] = []
    /// The goal being worked on. Codex starts its turns itself, the next right when one ends; `turnID` is nil in between.
    private var goal: Goal?
    private struct Goal {
        /// Codex's word for how it stands: with anything but `active` no other turn starts.
        var status = "active"
        /// Codex took it as active. Until then what comes says how the thread's goal stood before: told after each `thread/resume`.
        var isSet = false
        /// Turns in a row without a tool call, and whether this one had any.
        var idleTurns = 0, usedTool = false
        /// Why it's being halted from here.
        var halt: GoalEnd?
        /// Its turn goes too, also one that starts while the halt is on its way.
        var stopsTurn = false
        var isActive: Bool { status == "active" }
    }
    /// Pausing also reports the goal's usage, as still active: that's no goal to take over.
    private var isPausing = false
    private var lastError: String?
    /// The turn's last message so far: its result, as Claude Code's `result` has it.
    private var lastMessage: String?
    /// The commands running now, by item, subagents' too: Codex leaves them running when a turn is interrupted.
    private var commands: [String: Command] = [:]
    private struct Command {
        var thread: String, process: String
        /// The Session's turn it was started in, its subagents' commands too.
        var turn: String?
        var shown: RunningCommand
        var output = ""
        /// Its turn is over and it runs on.
        var outlived = false
        var stop: Stop?
        enum Stop { case turn, user }
        static let outputLimit = 16_000
    }
    /// What was last told of those that outlived their turn.
    private var shownCommands: [RunningCommand] = []
    /// Subagents' turns, by thread: they run on when their parent's turn is interrupted.
    private var otherTurns: [String: String] = [:]
    /// What each item streamed so far.
    private var streamed: [String: String] = [:]
    /// The files each patch changes, for its approval: the request doesn't say.
    private var patches: [String: JSONValue] = [:]
    /// Requests waiting for the user, by the JSON-RPC ID's text. Each kind takes another answer.
    private struct Approval { var id: JSONValue; var kind: Kind }
    private enum Kind {
        case approval, mcpCall, form, link
        /// The question IDs, by question.
        case questions([String: String])
        /// The permissions asked for.
        case permissions(JSONValue)
    }
    private var approvals: [String: Approval] = [:]

    public init(launcher: any CodexLaunching, lock: any SessionLocking, threadID: String? = nil,
                closeGrace: Duration = .seconds(3), stopGrace: Duration = .seconds(10)) {
        self.launcher = launcher
        self.lock = lock
        self.threadID = threadID
        self.closeGrace = closeGrace
        self.stopGrace = stopGrace
        (state, stateContinuation) = AsyncStream.makeStream(of: RunnerState.self)
        (events, eventContinuation) = AsyncStream.makeStream(of: RunnerEvent.self)
    }

    isolated deinit {
        readTask?.cancel()
        stateContinuation.finish()
        eventContinuation.finish()
    }

    public func observe(_ handle: @escaping @MainActor (RunnerEvent) -> Void) -> Task<Void, Never> {
        let events = events
        return Task { for await e in events { handle(e) } }
    }

    /// The same Session again: `start` resumes the thread it knows, if it knows one. A `.fork` names Codex's own IDs: the parent's thread and the
    /// last turn to keep (ADR 0218).
    public var nextLaunch: SessionLaunch? { sessionID.map { .resume($0) } }

    // MARK: Start and stop

    public func start(_ launch: SessionLaunch, cwd: URL) async throws {
        let session = launch.sessionID
        guard connection == nil else { throw RunnerError.alreadyRunning(session) }
        switch try lock.acquire(session) {
        case .acquired(let l): lease = l
        case .viewOnly(let reason): throw RunnerError.sessionLocked(session, reason)
        }
        let connection: any HeadlessConnection
        do { connection = try await launcher.launch(session: session, cwd: cwd) } catch {
            lease?.release()
            lease = nil
            throw error
        }
        let rpc = CodexRPC(connection)
        self.rpc = rpc
        sessionID = session
        (failureText, wasShutDown) = (nil, false)
        forgetTurn()
        (commands, shownCommands, otherTurns, finishedTurns) = ([:], [], [:], [])
        servedTools = appTools()
        connectorStartup = CodexConnectorStartup()
        generation += 1
        let generation = generation
        setState(.idle)
        readTask = Task { [weak self] in
            for await line in connection.stdoutLines { self?.receive(line, generation: generation) }
            let exit = await connection.waitForExit()
            self?.processExited(exit, generation: generation)
        }
        do {
            try await rpc.initialize()
            var fields = turnSettings().mode.threadPolicy
            fields["cwd"] = .string(cwd.path)
            let method: String
            if let threadID {
                try await pauseStoredGoal(threadID)
                method = "thread/resume"
                fields["threadId"] = .string(threadID)
                fields["excludeTurns"] = true
            } else if case .fork(_, let parent, let turn) = launch {  // the fork has its parent's tools (codex-facts)
                method = "thread/fork"
                fields["threadId"] = .string(parent.rawValue)
                fields["lastTurnId"] = turn.map(JSONValue.string)
                fields["excludeTurns"] = true
            } else {
                method = "thread/start"
                if !servedTools.codexTools.isEmpty { fields["dynamicTools"] = .array(servedTools.codexTools) }
            }
            let answer = try await openThread(method, fields, in: cwd)
            guard let id = answer["thread"]?["id"]?.stringValue else { throw CodexError(method: method, message: "no thread ID") }
            threadID = id
            // Only a resume says it. A new thread and a fork start without.
            threadPlans = answer["collaborationMode"]?["mode"]?.stringValue == "plan"
            threadModel = (answer["model"]?.stringValue, answer["reasoningEffort"]?.stringValue)
            isThreadUnused = method == "thread/start"  // a fork's file is there at once
            transcript = answer["thread"]?["path"]?.stringValue.map { URL(fileURLWithPath: $0) }
            if case .rewind(_, let turn) = launch {  // the thread goes on in a new file
                let reverted = try await request("thread/revert", ["threadId": .string(id), "beforeTurnId": .string(turn)])
                transcript = reverted["thread"]?["path"]?.stringValue.map { URL(fileURLWithPath: $0) } ?? transcript
            }
        } catch {
            await shutdown()
            throw error
        }
    }

    /// Closes stdin, which ends Codex and the commands it runs; a group kill alone would leave those (each leads a
    /// group of its own). Then makes sure of the process.
    public func shutdown() async {
        guard let connection else { return }
        wasShutDown = true
        let generation = generation
        await connection.closeInput()
        let grace = closeGrace
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(continuation)
            Task { _ = await connection.waitForExit(); once.resume() }
            Task { try? await Task.sleep(for: grace); once.resume() }
        }
        await connection.terminate()
        processExited(await connection.waitForExit(), generation: generation)
    }

    private func processExited(_ exit: HeadlessExit, generation: Int) {
        guard generation == self.generation, connection != nil else { return }
        if !wasShutDown {
            let detail = exit.stderr.split(separator: "\n").last.map { ": \($0)" } ?? ""
            failureText = "codex stopped" + detail
        }
        rpc?.close()
        rpc = nil
        readTask = nil
        withdrawApprovals()
        for call in toolCalls.values { call.cancel() }
        toolCalls = [:]
        for command in shownCommands { eventContinuation.yield(.commandEnded(id: command.id, .processEnded)) }
        commands = [:]
        showCommands()
        if goal != nil {
            goal = nil
            eventContinuation.yield(.goal(.halted(.processEnded)))
        }
        forgetTurn()
        // The file has the last word: a first turn may have begun without Codex having said so yet.
        if isThreadUnused, transcript.map({ FileManager.default.fileExists(atPath: $0.path) }) != true { (threadID, transcript) = (nil, nil) }
        isThreadUnused = false
        lease?.release()
        lease = nil
        let code: Int32? = if case .exited(let c) = exit.status { c } else { nil }
        setState(.exited(status: code))
    }

    // MARK: Goals (ADR 0226)

    public func pursue(_ objective: String, resuming: Bool) async throws {
        guard connection != nil, let threadID else { throw RunnerError.notRunning(nil) }
        guard turnID == nil, currentState == .idle else { throw CodexError(method: "thread/goal/set", message: "a turn is running") }
        // Codex takes the goal, and then starts no turn (codex-facts).
        guard !turnSettings().plans else { throw CodexError(method: "thread/goal/set", message: "Codex doesn’t work on a goal in plan mode. Leave it with /plan first") }
        lastError = nil
        goal = Goal()
        setState(.running)
        do {
            // Codex starts the turns, so what they run with has to be the thread's.
            _ = try await request("thread/settings/update", turnFields(plans: false).merging(["threadId": .string(threadID)]) { $1 })
            threadPlans = false
            // A new one counts from zero.
            if !resuming { _ = try? await request("thread/goal/clear", ["threadId": .string(threadID), "origin": "user"]) }
            if goal?.halt != nil { return endGoal() }  // stopped meanwhile
            let answer = try await request("thread/goal/set", ["threadId": .string(threadID), "origin": "user", "objective": .string(objective), "status": "active"])
            if let status = answer["goal"]?["status"]?.stringValue, status != "active", goal?.halt == nil {
                throw CodexError(method: "thread/goal/set", message: "Codex keeps it as \(status)")
            }
            goal?.isSet = true
            expectGoalTurn()
        } catch {
            goal = nil
            if turnID == nil, connection != nil {
                forgetTurn()
                setState(.idle)
            }
            throw error
        }
    }

    public func haltGoal() async throws { try await halt(.stopped, stopsTurn: false) }

    private func halt(_ end: GoalEnd, stopsTurn: Bool) async throws {
        guard goal != nil else { return }
        if goal?.halt == nil { goal?.halt = end }
        if stopsTurn { goal?.stopsTurn = true }
        try await pauseGoal()
    }

    private func pauseGoal() async throws {
        guard let threadID else { return }
        isPausing = true
        defer { isPausing = false }
        _ = try await request("thread/goal/set", ["threadId": .string(threadID), "origin": "user", "status": "paused"])
    }

    /// Resuming a thread with an active goal starts its next turn at once, also after the user stopped it: it's paused first.
    private func pauseStoredGoal(_ thread: String) async throws {
        let stored = try await request("thread/goal/get", ["threadId": .string(thread)])
        guard stored["goal"]?["status"]?.stringValue == "active" else { return }
        _ = try await request("thread/goal/set", ["threadId": .string(thread), "origin": "user", "status": "paused"])
    }

    private func goalChanged(_ update: JSONValue) {
        guard let status = update["status"]?.stringValue else { return }
        if goal == nil {
            guard status == "active", !isPausing, let objective = update["objective"]?.stringValue else { return }
            goal = Goal()
            eventContinuation.yield(.goal(.adopted(objective)))
            if turnID == nil { expectGoalTurn() }
        }
        if status == "active" { goal?.isSet = true }
        guard goal?.isSet == true || goal?.halt != nil else { return }
        goal?.status = status
        // Between turns nothing else says it's over.
        if status != "active", turnID == nil { endGoal() }
    }

    /// Codex starts the next turn in the same moment. If it doesn't, the Session would look busy for ever.
    private func expectGoalTurn() {
        guard goal != nil else { return }
        let generation = generation, seen = finishedTurns.count
        setState(.running)
        Task { [weak self, stopGrace] in
            try? await Task.sleep(for: stopGrace)
            guard let self, self.generation == generation, self.goal != nil, self.turnID == nil, self.finishedTurns.count == seen else { return }
            Task { try? await self.pauseGoal() }
            self.goal?.halt = .failed("Codex didn't go on with it")
            self.endGoal()
        }
    }

    /// Whether the goal goes on after this turn. Says so, or halts it.
    private func goalGoesOn(after status: String) -> Bool {
        guard var goal else { return false }
        goal.idleTurns = goal.usedTool ? 0 : goal.idleTurns + 1
        goal.usedTool = false
        self.goal = goal
        guard goal.isActive else { return false }
        if status == "completed" {
            // One more turn may start before the pause gets there; it finishes.
            if goal.idleTurns >= GoalEnd.idleTurnLimit, goal.halt == nil {
                Task { [weak self] in try? await self?.halt(.noProgress, stopsTurn: false) }
            }
            return true
        }
        // Stopped or refused, the goal is still active to Codex, and the next message would set it off again.
        if goal.halt == nil { Task { [weak self] in try? await self?.pauseGoal() } }
        return false
    }

    /// Between turns: the goal is over, and with it the long turn it was.
    private func endGoal() {
        guard goal != nil else { return }
        goalHalted(nil)
        forgetTurn()
        eventContinuation.yield(.turnEnded(TurnResult(subtype: "completed", isError: false, result: nil)))
        eventContinuation.yield(.transcriptWritten)
        setState(.idle)
    }

    /// `turn`: the status of the turn it ended with.
    private func goalHalted(_ turn: String?, error: String? = nil) {
        guard let goal else { return }
        self.goal = nil
        let end: GoalEnd = switch goal.status {
        case "complete": .met
        case "usageLimited": .usageLimit
        case "blocked": turn == "failed" ? .failed(error) : .blocked
        default: goal.halt ?? (turn == "failed" ? .failed(error) : .stopped)
        }
        eventContinuation.yield(.goal(.halted(end)))
    }

    // MARK: Turns

    /// Starts a turn, or joins the running one.
    public func send(_ prompt: String) async throws { try await send(prompt, images: []) }

    public func send(_ prompt: String, images: [PromptImage]) async throws {
        let before = lastSend
        let task = Task { [weak self] in
            _ = try? await before?.value
            try await self?.sendNow(prompt, images)
        }
        lastSend = task
        try await task.value
    }

    public func tellRunningTurn(_ note: String) async throws -> Bool {
        guard connection != nil, let threadID, let turnID, operation == nil else { return false }
        do {
            _ = try await request("turn/steer", ["threadId": .string(threadID), "expectedTurnId": .string(turnID), "input": input(note, [])])
            return true
        } catch let error as CodexError where error.saysNoActiveTurn { return false }
    }

    /// Images go as `data:` URLs: the file then holds them, where a path would only point at a file that can go.
    private func input(_ prompt: String, _ images: [PromptImage]) -> JSONValue {
        let text: [JSONValue] = prompt.isEmpty && !images.isEmpty ? [] : [["type": "text", "text": .string(prompt), "text_elements": .array([])]]
        let word = prompt.prefix { !$0.isWhitespace }
        let skill: [JSONValue] = word.hasPrefix("$") ? skillFile(String(word.dropFirst())).map {
            [["type": "skill", "name": .string(String(word.dropFirst())), "path": .string($0.path)]]
        } ?? [] : []
        return .array(images.map { ["type": "image", "url": .string("data:\($0.mediaType);base64,\($0.data.base64EncodedString())")] } + text + skill)
    }

    private func sendNow(_ prompt: String, _ images: [PromptImage]) async throws {
        guard connection != nil, let threadID else { throw RunnerError.notRunning(nil) }
        // A message meant for plan mode mustn't join a turn that does the work, nor the other way round: it waits for a turn of its own.
        while operation != nil || turnID != nil && goal == nil && turnSettings().plans != turnPlans {
            await withCheckedContinuation { turnWaiters.append($0) }
        }
        guard connection != nil else { throw RunnerError.notRunning(nil) }
        let input = input(prompt, images)
        goal?.idleTurns = 0
        if let turnID {
            do {
                _ = try await request("turn/steer", ["threadId": .string(threadID), "expectedTurnId": .string(turnID), "input": input])
                return
            } catch let error as CodexError where error.saysNoActiveTurn {}  // it just ended: a new turn, then
        }
        setState(.running)
        lastError = nil
        do {
            let plans = turnSettings().plans && goal == nil
            let fields = try turnFields(plans: plans)
            if plans { threadPlans = true }  // also if the answer never comes
            let answer = try await request("turn/start", fields.merging(["threadId": .string(threadID), "input": input]) { $1 })
            (threadPlans, turnPlans) = (plans, plans)
            if let id = answer["turn"]?["id"]?.stringValue { turnBegan(id) }
        } catch {
            if turnID == nil, goal == nil, connection != nil { setState(.idle) }
            throw error
        }
    }

    /// What goes with a turn. The mode is named only when it matters, so an ordinary turn stays as Codex has it by itself.
    private func turnFields(plans: Bool) throws -> [String: JSONValue] {
        var settings = turnSettings()
        settings.plans = plans
        var fields = settings.turnFields
        guard plans || threadPlans else { return fields }
        guard let model = settings.model ?? threadModel.id else {
            throw CodexError(method: "turn/start", message: "plan mode needs a model, and Codex didn’t say which one it uses. Pick one")
        }
        // These win over the turn's own model and effort. Without instructions Codex takes the mode's.
        fields["collaborationMode"] = ["mode": plans ? "plan" : "default", "settings": [
            "model": .string(model), "reasoning_effort": (settings.effort ?? threadModel.effort).map(JSONValue.string) ?? .null, "developer_instructions": .null,
        ]]
        return fields
    }

    public func perform(_ operation: AgentOperation, instructions: String, target: ReviewTarget?) async throws {
        guard connection != nil, let threadID else { throw RunnerError.notRunning(nil) }
        // Codex would stop the running turn for it.
        guard turnID == nil, currentState == .idle else { throw CodexError(method: "\(operation)", message: "a turn is running") }
        self.operation = operation
        lastError = nil
        setState(.running)
        do {
            switch operation {
            case .compact: _ = try await request("thread/compact/start", ["threadId": .string(threadID)])
            case .review:
                let what: JSONValue = switch target {
                case .against(let branch): ["type": "baseBranch", "branch": .string(branch)]
                case .commit(let sha): ["type": "commit", "sha": .string(sha)]
                case nil: instructions.isEmpty ? ["type": "uncommittedChanges"] : ["type": "custom", "instructions": .string(instructions)]
                }
                let answer = try await request("review/start", ["threadId": .string(threadID), "target": what])
                if let id = answer["turn"]?["id"]?.stringValue { turnBegan(id) }
            }
        } catch {
            if turnID == nil, connection != nil {
                forgetTurn()
                setState(.idle)
            }
            throw error
        }
    }

    private func turnBegan(_ id: String) {
        isThreadUnused = false
        guard !finishedTurns.contains(id), turnID != id else { return }
        turnID = id
        setState(.running)
        if goal != nil { eventContinuation.yield(.goal(.turn(note: nil))) }
        if stopWanted || goal?.stopsTurn == true { Task { try? await interrupt() } }
    }

    /// Stops the turn, its commands and its subagents. The state stays `running` until Codex says the turn is over; if it
    /// doesn't, its process is stopped.
    public func interrupt() async throws {
        guard connection != nil, let threadID else { throw RunnerError.notRunning(nil) }
        // Before the turn: Codex would start the next one. Not waited for, as Codex may be what hangs.
        if goal != nil, goal?.stopsTurn != true {
            if goal?.halt == nil { goal?.halt = .stopped }
            goal?.stopsTurn = true
            Task { [weak self] in try? await self?.pauseGoal() }
            await Task.yield()
        }
        guard let turn = turnID, operation != .review || reviewerTurn != nil else {
            stopWanted = currentState != .idle
            return
        }
        stopWanted = false
        let generation = generation
        Task { [weak self, stopGrace] in
            try? await Task.sleep(for: stopGrace)
            guard let self, self.generation == generation, self.turnID == turn, self.connection != nil else { return }
            self.eventContinuation.yield(.failed("Codex didn't stop, so its process was ended. The next message starts it again."))
            await self.shutdown()
        }
        // Not those an earlier turn left running: a server isn't this turn's.
        let running = commands.filter { $0.value.turn == turn }.keys, toStop = reviewerTurn ?? turn
        // Not waited for: an interrupt for a turn that is already over gets no answer.
        Task { [weak self] in _ = try? await self?.request("turn/interrupt", ["threadId": .string(threadID), "turnId": .string(toStop)]) }
        for command in running { terminate(command) }
        for (thread, turn) in otherTurns {
            Task { [weak self] in _ = try? await self?.request("turn/interrupt", ["threadId": .string(thread), "turnId": .string(turn)]) }
        }
    }

    private func terminate(_ id: String) {
        Task { [weak self] in try? await self?.stop(id, by: .turn) }
    }

    private func stop(_ id: String, by who: Command.Stop) async throws {
        guard let command = commands[id] else { return }
        commands[id]?.stop = who
        eventContinuation.yield(.commandStopped(id: id, true))
        showCommands()
        do {
            let answer = try await request("thread/backgroundTerminals/terminate", ["threadId": .string(command.thread), "processId": .string(command.process)])
            // Codex doesn't have it any more, so its end won't come either.
            if answer["terminated"]?.boolValue == false {
                eventContinuation.yield(.commandStopped(id: id, false))
                commandEnded(id, exitCode: nil)
            }
        } catch {
            commands[id]?.stop = nil  // it runs on
            eventContinuation.yield(.commandStopped(id: id, false))
            showCommands()
            throw error
        }
    }

    // MARK: Commands that outlive their turn

    public var hasRunningCommands: Bool { commands.values.contains(where: \.outlived) }
    public func stopCommand(_ id: String) async throws { try await stop(id, by: .user) }
    public func commandOutput(_ id: String) -> String { commands[id]?.output ?? "" }

    private func turnLeftCommands(of thread: String) {
        for (id, command) in commands where command.thread == thread { commands[id]?.outlived = true }
        showCommands()
    }

    /// One that goes with its stopped turn isn't told: it's over in a moment.
    private func showCommands() {
        let shown = commands.values.filter { $0.outlived && $0.stop != .turn }.map { c in
            var command = c.shown
            command.isStopping = c.stop == .user
            return command
        }.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        guard shown != shownCommands else { return }
        shownCommands = shown
        eventContinuation.yield(.runningCommands(shown))
    }

    private func commandEnded(_ id: String, exitCode: Int?) {
        guard let command = commands.removeValue(forKey: id) else { return }
        if shownCommands.contains(where: { $0.id == id }) {
            eventContinuation.yield(.commandEnded(id: id, command.stop == .user ? .stoppedByUser : .exited(exitCode)))
        }
        showCommands()
    }

    private func commandWrote(_ params: JSONValue) {
        guard let id = params["itemId"]?.stringValue, let delta = params["delta"]?.stringValue, commands[id] != nil else { return }
        commands[id]!.output += delta
        if commands[id]!.output.utf8.count > 2 * Command.outputLimit { commands[id]!.output = String(commands[id]!.output.suffix(Command.outputLimit)) }
    }

    /// Commands a stopped turn left running: started after the stop went out, or slow to end.
    private func terminateCommands(of thread: String) {
        for (id, command) in commands where command.thread == thread && !command.outlived { terminate(id) }
    }

    private func turnCompleted(_ turn: JSONValue) {
        let id = turn["id"]?.stringValue
        if let id { finishedTurns.insert(id) }
        guard turnID == nil || id == nil || id == turnID else { return }
        let status = turn["status"]?.stringValue ?? "failed"
        if status == "interrupted", let threadID { terminateCommands(of: threadID) }
        let error = turn["error"]?["message"]?.stringValue ?? lastError, plan = status == "completed" ? proposedPlan : nil
        let message = plan?.text ?? lastMessage
        withdrawApprovals()
        if goalGoesOn(after: status) {
            forgetTurn()
            eventContinuation.yield(.transcriptWritten)
            return expectGoalTurn()
        }
        goalHalted(status, error: error)
        forgetTurn()
        if let plan { eventContinuation.yield(.planProposed(plan)) }
        if status == "failed" { eventContinuation.yield(.failed("Codex: \(error ?? "the turn failed")")) }
        eventContinuation.yield(.turnEnded(TurnResult(subtype: status, isError: status == "failed", result: error ?? message)))
        eventContinuation.yield(.transcriptWritten)
        setState(.idle)
    }

    private func forgetTurn() {
        (turnID, stopWanted, lastError, lastMessage) = (nil, false, nil, nil)
        (operation, reviewerTurn, turnPlans, proposedPlan) = (nil, nil, false, nil)
        for waiter in turnWaiters { waiter.resume() }
        turnWaiters = []
        // Subagents run on after their parent's turn; their commands are left when their own turn ends.
        if let threadID { turnLeftCommands(of: threadID) }
        (streamed, patches) = ([:], [:])
    }

    // MARK: Approvals

    public func respond(to requestID: String, with decision: PermissionDecision) async throws {
        guard let approval = approvals[requestID] else { throw RunnerError.unknownRequest(requestID) }
        try await write(["id": approval.id, "result": Self.result(approval.kind, decision)])
        approvals[requestID] = nil
        approvalsChanged()
    }

    /// An MCP server may ask outside a turn.
    private func approvalsChanged() {
        if approvals.isEmpty, currentState == .awaitingApproval { setState(turnID == nil ? .idle : .running) }
    }

    /// `decline`: the turn goes on without it; `cancel` would end an approval's turn.
    private static func result(_ kind: Kind, _ decision: PermissionDecision) -> JSONValue {
        switch (kind, decision) {
        case (.approval, .allow): return ["decision": "accept"]
        case (.approval, .allowAndUpdate): return ["decision": "acceptForSession"]
        case (.approval, .deny): return ["decision": "decline"]
        case (.mcpCall, .allow): return ["action": "accept", "content": .object([:]), "_meta": .null]
        case (.mcpCall, .allowAndUpdate(_, let updates)):
            let always = updates.contains { $0["destination"]?.stringValue == "userSettings" }
            return ["action": "accept", "content": .object([:]), "_meta": ["persist": always ? "always" : "session"]]
        case (.form, .allow(let values)), (.form, .allowAndUpdate(let values, _)): return ["action": "accept", "content": values, "_meta": .null]
        case (.link, .allow), (.link, .allowAndUpdate): return ["action": "accept", "content": .null, "_meta": .null]
        case (.mcpCall, .deny), (.form, .deny), (.link, .deny): return ["action": "decline", "content": .null, "_meta": .null]
        case (.questions(let ids), .allow(let input)), (.questions(let ids), .allowAndUpdate(let input, _)):
            var answers: [String: JSONValue] = [:]
            for (question, answer) in input["answers"]?.objectValue ?? [:] { ids[question].map { answers[$0] = ["answers": [answer]] } }
            return ["answers": .object(answers)]
        case (.questions, .deny): return ["answers": .object([:])]
        case (.permissions(let asked), .allow): return ["permissions": asked, "scope": "turn"]
        case (.permissions(let asked), .allowAndUpdate): return ["permissions": asked, "scope": "session"]
        case (.permissions, .deny): return ["permissions": .object([:]), "scope": "turn"]
        }
    }

    private func withdraw(_ key: String) {
        guard approvals.removeValue(forKey: key) != nil else { return }
        eventContinuation.yield(.requestWithdrawn(id: key))
        approvalsChanged()
    }

    private func withdrawApprovals() { for key in Array(approvals.keys) { withdraw(key) } }

    private static func key(_ id: JSONValue) -> String {
        switch id {
        case .string(let s): "codex-" + s
        case .number(let n): "codex-\(Int(n))"
        default: "codex-?"
        }
    }

    /// Every request gets an answer: Codex waits for it.
    private func serverRequest(_ method: String, id: JSONValue, _ params: JSONValue) {
        let session: [JSONValue] = [["type": "acceptForSession", "destination": "session", "help": "Codex won’t ask for this again in this Session."]]
        switch method {
        case "item/commandExecution/requestApproval":
            let call = CodexItem.command(params["command"] ?? .null, actions: [])
            let offered = params["availableDecisions"]?.arrayValue
            var reason = params["reason"]?.stringValue
            if let host = params["networkApprovalContext"]?["host"]?.stringValue {
                reason = [reason, "Connects to \(host)."].compactMap(\.self).joined(separator: " ")
            }
            // More than the command itself: the user must see it to allow it.
            if let extra = params["additionalPermissions"], extra != .null, let data = try? JSONEncoder().encode(extra) {
                reason = [reason, "Also asks for: \(String(decoding: data, as: UTF8.self))"].compactMap(\.self).joined(separator: " ")
            }
            ask(ToolPermissionRequest(requestID: Self.key(id), toolName: call.name, input: call.input, description: reason,
                                      permissionSuggestions: offered?.contains("acceptForSession") == true ? session : []), id)
        case "item/fileChange/requestApproval":
            let calls = params["itemId"]?.stringValue.flatMap { patches[$0] }.map(CodexItem.calls) ?? []
            // One file shows as its edit; several, or a change that isn't known, as what there is to show.
            var input: JSONValue = calls.count == 1 ? calls[0].input : ["files": .array(calls.map(\.input))]
            if case .object(var fields) = input, let root = params["grantRoot"], root != .null {
                fields["grantRoot"] = root
                input = .object(fields)
            }
            ask(ToolPermissionRequest(requestID: Self.key(id), toolName: calls.count == 1 ? calls[0].name : "Edit files", input: input,
                                      description: params["reason"]?.stringValue, permissionSuggestions: session), id)
        case "item/permissions/requestApproval":
            // Without the `null`s: the answer's type has no place for them.
            let asked = (params["permissions"]?.objectValue ?? [:]).filter { $0.value != .null }
            var request = ToolPermissionRequest(requestID: Self.key(id), toolName: "request_permissions", input: .object(asked),
                                                description: params["reason"]?.stringValue, permissionSuggestions: session)
            request.displayName = "more access"
            request.access = Self.access(asked)
            ask(request, id, .permissions(.object(asked)))
        case "item/tool/requestUserInput":
            let questions = params["questions"]?.arrayValue ?? []
            let ids = questions.compactMap { q in q["question"]?.stringValue.flatMap { text in q["id"]?.stringValue.map { (text, $0) } } }
            ask(ToolPermissionRequest(requestID: Self.key(id), toolName: ToolPermissionRequest.questionTool, input: ["questions": .array(questions)],
                                      description: nil), id, .questions(Dictionary(ids) { first, _ in first }))
        case "mcpServer/elicitation/request":
            if let request = Self.mcpCall(params, key: Self.key(id), session: session) { return ask(request, id, .mcpCall) }
            // An approval of a kind that isn't known mustn't pass for a server's own form.
            if params["_meta"]?["codex_approval_kind"] == nil, let server = params["serverName"]?.stringValue,
               let form = MCPForm(server: server, params) {
                var request = ToolPermissionRequest(requestID: Self.key(id), toolName: "elicitation", input: .object([:]), description: nil)
                request.form = form
                return ask(request, id, form.url == nil ? .form : .link)
            }
            refuse(id, ["result": ["action": "cancel", "content": .null, "_meta": .null]], "input for an MCP server")
        case "item/tool/call":
            callAppTool(id, params)
        default:
            refuse(id, ["error": ["code": -32601, "message": "not supported by this client"]], method)
        }
    }

    /// Answers an App tool's call once the tool is done, off to the side: one may wait for the user.
    private func callAppTool(_ id: JSONValue, _ params: JSONValue) {
        func answer(_ text: String, isError: Bool) {
            Task { [weak self] in
                try? await self?.write(["id": id, "result": ["contentItems": [["type": "inputText", "text": .string(text)]], "success": .bool(!isError)]])
            }
        }
        // Subagents have the thread's tools too, but the app's are about the Session.
        guard params["threadId"]?.stringValue == threadID else {
            return answer("Not available to subagents: only the main agent uses this tool. Go on without it.", isError: true)
        }
        guard let tool = servedTools.codexTool(namespace: params["namespace"]?.stringValue, params["tool"]?.stringValue) else {
            return answer("Not available in this session. Go on without it, and don't call it again.", isError: true)
        }
        let item = params["callId"]?.stringValue ?? Self.key(id)
        toolCalls[item] = Task { [weak self] in
            let (text, isError) = await tool.handler(AppToolCall(arguments: params["arguments"] ?? .object([:]), toolUseID: item))
            guard !Task.isCancelled else { return }
            self?.toolCalls[item] = nil
            answer(text, isError: isError)
        }
    }

    /// The MCP tool call an elicitation asks for; nil when it wants something else, or more than a yes or no.
    private static func mcpCall(_ params: JSONValue, key: String, session: [JSONValue]) -> ToolPermissionRequest? {
        guard let meta = params["_meta"], meta["codex_approval_kind"]?.stringValue == "mcp_tool_call",
              let server = params["serverName"]?.stringValue, let tool = meta["tool_name"]?.stringValue,
              params["requestedSchema"]?["required"]?.arrayValue?.isEmpty ?? true else { return nil }
        func offers(_ scope: String) -> Bool {
            meta["persist"]?.stringValue == scope || meta["persist"]?.arrayValue?.contains(.string(scope)) == true
        }
        // Codex writes this rule itself; the app never edits its config (ADR 0224).
        let always: [JSONValue] = [["type": "acceptAlways", "destination": "userSettings",
                                    "help": "Codex won’t ask for this tool again. It keeps the rule in its config.toml, where you can remove it."]]
        var request = ToolPermissionRequest(requestID: key, toolName: "mcp__\(server)__\(tool)", input: meta["tool_params"] ?? .null,
                                            description: nil,
                                            permissionSuggestions: (offers("session") ? session : []) + (offers("always") ? always : []))
        request.displayName = tool
        return request
    }

    /// The access asked for, in words; what isn't known is shown as it came, so nothing is granted unseen.
    private static func access(_ asked: [String: JSONValue]) -> [String] {
        func raw(_ value: JSONValue) -> String { (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "?" }
        var lines: [String] = []
        for (kind, value) in asked.sorted(by: { $0.key < $1.key }) {
            let fields = (value.objectValue ?? [:]).filter { $0.value != .null }
            switch kind {
            case "network" where fields == ["enabled": true]:
                lines.append("Use the network")
            case "fileSystem" where fields["globScanMaxDepth"] == nil:
                // `entries` says all; `read` and `write` are its older form.
                let entries = fields["entries"]?.arrayValue ?? ["read", "write"].flatMap { access in
                    (fields[access]?.arrayValue ?? []).map { ["access": .string(access), "path": ["type": "path", "path": $0]] }
                }
                for entry in entries {
                    let path = entry["path"]?["type"] == "path" ? entry["path"]?["path"]?.stringValue : nil
                    switch (entry["access"]?.stringValue, path) {
                    case ("read", let path?): lines.append("Read \(path)")
                    case ("write", let path?): lines.append("Write to \(path)")
                    default: lines.append(raw(entry))
                    }
                }
            default:
                lines.append("\(kind): \(raw(value))")
            }
        }
        return lines
    }

    /// What a message asks, in the question card's shape. The models that ask this way don't wait for a result (codex-facts).
    private static func question(_ item: JSONValue, id: String) -> ToolPermissionRequest? {
        guard item["delivery"] == "async", let asked = item["questions"]?.arrayValue, !asked.isEmpty else { return nil }
        let questions = asked.map { q -> JSONValue in
            ["question": q["title"] ?? "", "options": .array((q["options"]?.arrayValue ?? []).map { ["label": $0] })]
        }
        return ToolPermissionRequest(requestID: "codex-question-" + id, toolName: ToolPermissionRequest.questionTool,
                                     input: ["questions": .array(questions)], description: nil)
    }

    private func ask(_ request: ToolPermissionRequest, _ id: JSONValue, _ kind: Kind = .approval) {
        approvals[request.requestID] = Approval(id: id, kind: kind)
        eventContinuation.yield(.request(request))
        setState(.awaitingApproval)
    }

    private func refuse(_ id: JSONValue, _ answer: [String: JSONValue], _ what: String) {
        eventContinuation.yield(.failed("Codex asked for \(what), which isn't supported here yet. It was refused."))
        Task { [weak self] in try? await self?.write(.object(answer.merging(["id": id]) { $1 })) }
    }

    /// Names the thread, in Codex's own list too.
    public func rename(_ name: String) async throws {
        guard let threadID else { throw RunnerError.notRunning(nil) }
        _ = try await request("thread/name/set", ["threadId": .string(threadID), "name": .string(name)])
    }

    // MARK: Models

    /// The skills Codex offers in the Session's folder.
    public func skills(in folder: URL) async throws -> [CodexSkill] {
        let answer = try await request("skills/list", ["cwds": [.string(folder.path)]])
        return (answer["data"]?.arrayValue ?? []).flatMap { $0["skills"]?.arrayValue ?? [] }.compactMap(CodexSkill.init)
    }

    /// The models Codex offers now, and its config's own pick.
    public func catalog() async throws -> CodexCatalog {
        var models: [CodexCatalog.Model] = [], cursor: String?
        repeat {
            let page = try await request("model/list", cursor.map { ["cursor": .string($0)] } ?? [:])
            models += CodexCatalog.models(ofList: page)
            cursor = page["nextCursor"]?.stringValue
        } while cursor != nil
        let config = try await request("config/read", [:])["config"]
        return CodexCatalog(models: models, configModel: config?["model"]?.stringValue,
                            configEffort: config?["model_reasoning_effort"]?.stringValue)
    }

    public func loginStatus() async throws -> AccountAuthStatus { try await CodexLogin.status { try await self.request($0, $1) } }

    /// The plan's limits now, without a model call. Nil: it has none this app knows.
    public func planLimits() async throws -> PlanLimits? {
        PlanLimits(codexRead: try await request(PlanLimits.codexRequest.method, PlanLimits.codexRequest.params))
    }

    // MARK: Messages

    private func write(_ message: JSONValue) async throws {
        guard let rpc else { throw RunnerError.notRunning(nil) }
        lastActivity = .now
        try await rpc.write(message)
    }

    func request(_ method: String, _ params: [String: JSONValue], timeout: Duration = .seconds(30)) async throws -> JSONValue {
        guard let rpc else { throw RunnerError.notRunning(nil) }
        lastActivity = .now
        return try await rpc.request(method, params, timeout: timeout)
    }

    private func receive(_ line: String, generation: Int) {
        guard generation == self.generation, let rpc else { return }
        lastActivity = .now
        switch rpc.receive(line) {
        case .request(let method, let id, let params): serverRequest(method, id: id, params)
        case .notification(let method, let params): notification(method, params)
        case nil: break
        }
    }

    private func notification(_ method: String, _ params: JSONValue) {
        if let thread = params["threadId"]?.stringValue, let threadID, thread != threadID {
            // A subagent's: only its turn and its commands matter, so a stop reaches them.
            switch method {
            case "turn/started": otherTurns[thread] = params["turn"]?["id"]?.stringValue
            case "turn/completed":
                otherTurns[thread] = nil
                if params["turn"]?["status"]?.stringValue == "interrupted" { terminateCommands(of: thread) }
                turnLeftCommands(of: thread)
            case "item/started": commandStarted(params["item"] ?? .null, thread: thread)
            case "item/completed": if let item = params["item"], let id = item["id"]?.stringValue { commandEnded(id, exitCode: item["exitCode"]?.doubleValue.map { Int($0) }) }
            case "item/commandExecution/outputDelta": commandWrote(params)
            default: break
            }
            return
        }
        switch method {
        case "turn/started":
            guard let id = params["turn"]?["id"]?.stringValue else { return }
            // A review's turn has the ID from its request's answer; this is the reviewer's.
            guard operation == .review else { return turnBegan(id) }
            reviewerTurn = id
            if stopWanted, turnID != nil { Task { try? await interrupt() } }
        case "turn/completed":
            turnCompleted(params["turn"] ?? .null)
        case "thread/goal/updated":
            goalChanged(params["goal"] ?? .null)
        case "thread/goal/cleared":
            if goal?.halt == nil, turnID != nil || currentState == .idle { goal?.status = "cleared" }
        case "item/started":
            itemStarted(params["item"] ?? .null)
        case "item/completed":
            itemCompleted(params["item"] ?? .null)
        case "item/agentMessage/delta", "item/plan/delta":
            guard let id = params["itemId"]?.stringValue, let delta = params["delta"]?.stringValue else { return }
            streamed[id, default: ""] += delta
            eventContinuation.yield(.reply(id: id, .text(0, delta)))
        case "item/reasoning/summaryPartAdded":
            guard let id = params["itemId"]?.stringValue, streamed[id]?.isEmpty == false else { return }
            eventContinuation.yield(.reply(id: id, .thinking(0, "\n\n", narrates: false)))
        case "item/reasoning/summaryTextDelta":
            guard let id = params["itemId"]?.stringValue, let delta = params["delta"]?.stringValue else { return }
            streamed[id, default: ""] += delta
            eventContinuation.yield(.reply(id: id, .thinking(0, delta, narrates: false)))
        case "item/commandExecution/outputDelta": commandWrote(params)
        case "skills/changed": skillsChanged()
        case "account/rateLimits/updated":
            if let limits = PlanLimits(codex: params["rateLimits"] ?? .null, isPartial: true) { eventContinuation.yield(.planLimits(limits)) }
        case "mcpServer/startupStatus/updated": connectorStartup.note(params)
        case "serverRequest/resolved":
            if let id = params["requestId"] { withdraw(Self.key(id)) }
        case "error":
            if CodexLogin.isRefused(params["error"]?["codexErrorInfo"] ?? .null) { eventContinuation.yield(.notLoggedIn) }
            // Codex tries again by itself; otherwise the turn's end says it failed.
            if params["willRetry"]?.boolValue != true { lastError = params["error"]?["message"]?.stringValue }
        default:
            break
        }
    }

    private func commandStarted(_ item: JSONValue, thread: String) {
        guard CodexItem.type(item) == "CommandExecution", let id = item["id"]?.stringValue,
              let process = item["processId"]?.stringValue else { return }
        commands[id] = Command(thread: thread, process: process, turn: turnID,
                               shown: RunningCommand(id: id, command: CodexItem.script(item["command"] ?? .null), startedAt: Date(), bySubagent: thread != threadID))
    }

    private func itemStarted(_ item: JSONValue) {
        guard let id = item["id"]?.stringValue, let type = CodexItem.type(item) else { return }
        switch type {
        case "UserMessage", "ContextCompaction", "EnteredReviewMode", "ExitedReviewMode": return
        case "AgentMessage", "Plan": eventContinuation.yield(.reply(id: id, .blockStarted(0, kind: "text")))
        case "Reasoning": eventContinuation.yield(.reply(id: id, .blockStarted(0, kind: "thinking")))
        default:
            goal?.usedTool = true
            if let threadID { commandStarted(item, thread: threadID) }
            if type == "FileChange" { patches[id] = item }
            // One block, as the item is one line in the file, also when a patch changes several files.
            eventContinuation.yield(.reply(id: id, .blockStarted(0, kind: "tool_use")))
            eventContinuation.yield(.toolCalls(replyID: id, CodexItem.calls(item).map { LiveToolCall(name: $0.name, kind: $0.kind, input: $0.input) }))
        }
    }

    private func itemCompleted(_ item: JSONValue) {
        guard let id = item["id"]?.stringValue, let type = CodexItem.type(item) else { return }
        commandEnded(id, exitCode: item["exitCode"]?.doubleValue.map { Int($0) })
        patches[id] = nil
        // Still open here: Codex gave up on it (the turn was stopped).
        toolCalls.removeValue(forKey: id)?.cancel()
        if type == "AgentMessage" { lastMessage = item["text"]?.stringValue ?? lastMessage }
        if type == "Plan", let text = item["text"]?.stringValue, !text.isEmpty { proposedPlan = ProposedPlan(id: id, text: text) }
        // A text that never streamed, or whose end didn't, is shown from here.
        if type == "AgentMessage" || type == "Plan", let text = item["text"]?.stringValue, text.hasPrefix(streamed[id] ?? "") {
            let rest = String(text.dropFirst((streamed[id] ?? "").count))
            if !rest.isEmpty { eventContinuation.yield(.reply(id: id, .text(0, rest))) }
        }
        streamed[id] = nil
        if !["UserMessage", "ContextCompaction", "EnteredReviewMode", "ExitedReviewMode"].contains(type) {
            eventContinuation.yield(.reply(id: id, .blockEnded(0)))
            eventContinuation.yield(.reply(id: id, .ended))
        }
        if type == "AgentMessage", let question = Self.question(item, id: id) { eventContinuation.yield(.question(question)) }
        eventContinuation.yield(.transcriptWritten)
    }

    private func setState(_ new: RunnerState) {
        guard new != currentState else { return }
        currentState = new
        stateContinuation.yield(new)
    }
}
