import AppCore
import Foundation
import Processes

/// A Runner behind the native composer: it reports what happens in a turn as `RunnerEvent`s and asks for approvals.
/// One per harness; the UI's `SessionRuntime` knows only this.
@MainActor
public protocol ChatRunner: SessionRunner {
    var isProcessRunning: Bool { get }
    /// The app stopped the process itself (or is stopping it).
    var wasShutDown: Bool { get }
    /// Why the process ended unexpectedly, in words for the user. Set before `state` reports `exited`.
    var failureText: String? { get }
    /// What to pass to `start` to continue this Session after the process ended.
    var nextLaunch: SessionLaunch? { get }
    /// Calls `handle` with every event, in order, until the task is cancelled. One consumer.
    func observe(_ handle: @escaping @MainActor (RunnerEvent) -> Void) -> Task<Void, Never>
    /// Starts one between turns; it runs as a turn of its own.
    func perform(_ operation: AgentOperation, instructions: String, target: ReviewTarget?) async throws
    /// Stops one of the commands that run on after their turn (`RunnerEvent.runningCommands`).
    func stopCommand(_ id: String) async throws
    /// The end of what such a command wrote so far. Asked for while it's looked at, as it can write a lot.
    func commandOutput(_ id: String) -> String
    /// Tells the agent something in the turn that runs. False, and nothing is told, when none does: it never starts one.
    func tellRunningTurn(_ note: String) async throws -> Bool
    /// Works towards `objective`, turn after turn without being asked, until it's met or halted (ADR 0226). To the app that's one
    /// long turn: the state stays `running`, `.goal` events tell its steps, and `turnEnded` comes once, after `.halted`. Only
    /// between turns. `resuming`: the same goal goes on after a halt.
    func pursue(_ objective: String, resuming: Bool) async throws
    /// The running turn finishes and no other starts. `interrupt` halts the goal too. Nothing but `pursue` starts it again.
    func haltGoal() async throws
    /// Answers a pending request.
    func respond(to requestID: String, with decision: PermissionDecision) async throws
}

/// What happens in a turn, whatever the harness. A reply's `id` is the one its lines have in the transcript file, so
/// the live row goes when they land.
public enum RunnerEvent: Sendable, Equatable {
    case reply(id: String, ReplyChange)
    /// The tool calls of a reply, once their names and inputs are known.
    case toolCalls(replyID: String, [LiveToolCall])
    /// A tool approval, a question or a plan waits for the user.
    case request(ToolPermissionRequest)
    /// The agent asked something and doesn't wait for a result: the answer is an ordinary message, also after the turn.
    case question(ToolPermissionRequest)
    /// The agent proposed a plan and its turn is over: nothing waits for the answer, which is an ordinary message.
    case planProposed(ProposedPlan)
    /// A request is over without an answer from here.
    case requestWithdrawn(id: String)
    case turnEnded(TurnResult)
    /// Something went wrong that the user should read; the process goes on.
    case failed(String)
    /// The commands that run on after the turn that started them, oldest first: all of them, each time that changes.
    case runningCommands([RunningCommand])
    /// One of those is over. Comes before the list without it.
    case commandEnded(id: String, CommandEnd)
    /// The app has a command stopped, on its own or with its turn: told before it ends, so that its line isn't taken for a failure.
    /// `false`: it wasn't stopped after all.
    case commandStopped(id: String, Bool)
    /// What a goal does (`ChatRunner.pursue`).
    case goal(GoalEvent)
    /// The harness wrote to the transcript file.
    case transcriptWritten
    /// The plan's limits as the harness reported them with a turn.
    case planLimits(PlanLimits)
    /// The model refused the login, or there is none.
    case notLoggedIn
    /// What only Claude Code has: `system/init`, permission modes, Remote Control, local commands.
    case claude(HeadlessEvent)
}

/// A shell command of the agent's that outlived its turn: a server, a watcher, a long build.
public struct RunningCommand: Sendable, Equatable, Identifiable {
    /// Its step's ID in the transcript, where it shows once it's over.
    public var id: String
    public var command: String
    public var startedAt: Date
    public var bySubagent: Bool
    /// The user asked for it to stop; it's gone when the harness says so.
    public var isStopping = false

    public init(id: String, command: String, startedAt: Date, bySubagent: Bool = false, isStopping: Bool = false) {
        (self.id, self.command, self.startedAt, self.bySubagent, self.isStopping) = (id, command, startedAt, bySubagent, isStopping)
    }
}

public enum CommandEnd: Sendable, Equatable {
    /// By itself; nil: the exit code isn't known.
    case exited(Int?)
    case stoppedByUser
    /// With the harness's process.
    case processEnded
}

public enum GoalEvent: Sendable, Equatable {
    /// The agent set itself this goal, as the user asked it to in words.
    case adopted(String)
    /// It goes on with another turn. `note`: why the goal isn't met yet, where the harness says so.
    case turn(note: String?)
    /// No more turns for it; it rests until `pursue`.
    case halted(GoalEnd)
}

public enum GoalEnd: Sendable, Equatable {
    /// The harness says it's met.
    case met
    /// The agent can't go on without the user.
    case blocked
    /// Several turns in a row did nothing but talk.
    case noProgress
    case usageLimit
    case failed(String?)
    /// By the user, or by the app for them.
    case stopped
    case processEnded

    /// So many turns without a tool call are no progress.
    static let idleTurnLimit = 3
}

public enum ReplyChange: Sendable, Equatable {
    /// `kind` is `text`, `thinking`, `tool_use`, …
    case blockStarted(Int, kind: String)
    case text(Int, String)
    /// `narrates`: it's the agent's text, streamed as thinking (cli-facts, "Narration").
    case thinking(Int, String, narrates: Bool)
    case blockEnded(Int)
    case ended
}

public struct LiveToolCall: Sendable, Equatable {
    public var name: String
    public var kind: ToolKind
    public var input: JSONValue

    public init(name: String, kind: ToolKind? = nil, input: JSONValue) {
        self.name = name
        self.kind = kind ?? .ofClaudeTool(name)
        self.input = input
    }
}

/// Claude Code's stream as `RunnerEvent`s. Subagents' streams stay out.
struct ClaudeEventAdapter {
    /// Each streaming message's `thinking_display`, until it ends.
    private var thinkingDisplay: [String: String] = [:]

    mutating func events(_ event: HeadlessEvent) -> [RunnerEvent] {
        switch event {
        case .streamEvent(let e):
            guard e.parentToolUseID == nil, let id = e.apiMessageID, let change = change(e, id) else { return [] }
            return [.reply(id: id, change)]
        case .assistant(let m):
            // The line itself first: it can carry a login error or a local command's text.
            guard m.parentToolUseID == nil, let id = m.messageID else { return [.claude(event)] }
            let calls = m.contentBlocks.filter { $0["type"]?.stringValue == "tool_use" }.compactMap { c in
                c["name"]?.stringValue.map { LiveToolCall(name: $0, input: c["input"] ?? .null) }
            }
            return [.claude(event), .toolCalls(replyID: id, calls)]
        case .controlRequest(let r):
            if case .canUseTool(let tool) = r.body { return [.request(tool)] }
            return [.claude(event)]
        case .controlCancel(let id):
            return [.requestWithdrawn(id: id)]
        case .goal(let goal):
            return [.goal(goal)]
        case .rateLimit(let info):
            return PlanLimits(rateLimitInfo: info).map { [.planLimits($0)] } ?? []
        case .result(let r):
            thinkingDisplay = [:]
            return [.turnEnded(r)]
        default:
            return [.claude(event)]
        }
    }

    private mutating func change(_ e: StreamEvent, _ id: String) -> ReplyChange? {
        let change: ReplyChange
        let display = e.thinkingDisplay ?? thinkingDisplay[id]
        switch e.kind {
        case .contentBlockStart(let i, let type): change = .blockStarted(i, kind: type ?? "?")
        case .textDelta(let i, let t): change = .text(i, t)
        case .thinkingDelta(let i, let t): change = .thinking(i, t, narrates: !t.isEmpty && display == "updates")
        case .contentBlockStop(let i): change = .blockEnded(i)
        case .messageStop: change = .ended
        case .messageStart, .inputJSONDelta, .messageDelta, .other: return nil
        }
        thinkingDisplay[id] = display
        return change
    }
}

extension HeadlessRunner: ChatRunner {
    /// Claude Code's own background tasks aren't followed.
    public func stopCommand(_ id: String) async throws {}
    public func commandOutput(_ id: String) -> String { "" }
    public func tellRunningTurn(_ note: String) async throws -> Bool { false }  // only commands' ends are told so far

    public func observe(_ handle: @escaping @MainActor (RunnerEvent) -> Void) -> Task<Void, Never> {
        let events = events
        return Task {
            var adapter = ClaudeEventAdapter()
            for await e in events { for event in adapter.events(e) { handle(event) } }
        }
    }

    public var failureText: String? {
        switch failure {
        case nil: nil
        case .permissionPromptToolRejected:
            "This claude version rejected --permission-prompt-tool, so approvals can't be shown here. Use the terminal for this Session."
        case .exitedDuringTurn(let status, let stderr):
            "claude stopped in the middle of the turn (\(Self.words(status)))" + (stderr.split(separator: "\n").last.map { ": \($0)" } ?? "")
        case let f?: "claude stopped: \(f)"
        }
    }
}

extension HeadlessRunner {
    fileprivate static func words(_ status: ExitStatus?) -> String {
        switch status {
        case .exited(let code)?: "exit code \(code)"
        case .signaled(let signal)?: "signal \(signal)"
        case nil: "no exit status"
        }
    }
}

/// A plan the agent proposed in plan mode (ADR 0072), whether a request waits for the answer or not.
public struct ProposedPlan: Sendable, Equatable, Identifiable {
    /// The request's, or the harness's own for the plan.
    public var id: String
    /// Markdown.
    public var text: String

    public init(id: String, text: String) { (self.id, self.text) = (id, text) }
}
