import AppCore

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
    /// A request is over without an answer from here.
    case requestWithdrawn(id: String)
    case turnEnded(TurnResult)
    /// Something went wrong that the user should read; the process goes on.
    case failed(String)
    /// The harness wrote to the transcript file.
    case transcriptWritten
    /// What only Claude Code has: `system/init`, permission modes, Remote Control, plan limits, local commands.
    case claude(HeadlessEvent)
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
        case let f?: "claude stopped: \(f)"
        }
    }
}
