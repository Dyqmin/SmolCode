import AppCore
import Foundation

/// One stdout line of `claude -p --output-format stream-json`, decoded leniently: anything unknown or
/// malformed becomes `.unsupported`, never an error. Formats: docs/architecture/cli-facts.md
/// ("Headless control channel", "Slash commands and skills in `-p`").
public enum HeadlessEvent: Sendable, Equatable {
    /// `system/init`: starts every turn.
    case initialized(SystemInit)
    /// `system/status` (`status: "requesting"`, `permissionMode`).
    case status(SystemStatus)
    /// `system/permission_denied`: a tool was denied without asking (should not happen with
    /// `--permission-prompt-tool stdio`).
    case permissionDenied(PermissionDenied)
    /// `stream_event`: a raw API streaming event (`--include-partial-messages`).
    case streamEvent(StreamEvent)
    /// `assistant`: one finished content block. `uuid` equals the persisted JSONL line's.
    case assistant(StreamMessage)
    /// `user`: a tool result (or a replayed prompt). `uuid` equals the persisted JSONL line's.
    case user(StreamMessage)
    /// `control_request` from the CLI (approvals, questions, plans).
    case controlRequest(ControlRequest)
    /// `control_response` from the CLI (for example to an interrupt).
    case controlResponse(ControlResponse)
    /// `control_cancel_request`: the CLI withdrew a request it sent (an approval answered on claude.ai or the
    /// phone through Remote Control, ADR 0064).
    case controlCancel(requestID: String)
    /// `system/bridge_state`: the Remote Control link's state (ADR 0064).
    case bridgeState(BridgeState)
    /// `rate_limit_event`: plan usage. The payload is undocumented, so it's kept raw.
    case rateLimit(JSONValue)
    /// `result`: the turn finished.
    case result(TurnResult)
    /// What a goal does, told by the Runner: the stream has it only as messages.
    case goal(GoalEvent)
    /// Anything else: an unknown `type` or `subtype`, or a line that isn't a JSON object.
    case unsupported(type: String?, line: String)

    public init(line: String) {
        guard let data = line.data(using: .utf8),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              let type = json["type"]?.stringValue else {
            self = .unsupported(type: nil, line: line)
            return
        }
        let event: HeadlessEvent? = switch type {
        case "system":
            switch json["subtype"]?.stringValue {
            case "init": .initialized(SystemInit(json))
            case "status": .status(SystemStatus(json))
            case "permission_denied": .permissionDenied(PermissionDenied(json))
            case "bridge_state": .bridgeState(BridgeState(json))
            default: nil
            }
        case "stream_event": StreamEvent(json).map(HeadlessEvent.streamEvent)
        case "assistant": StreamMessage(json).map(HeadlessEvent.assistant)
        case "user": StreamMessage(json).map(HeadlessEvent.user)
        case "control_request": ControlRequest(json).map(HeadlessEvent.controlRequest)
        case "control_response": ControlResponse(json).map(HeadlessEvent.controlResponse)
        case "control_cancel_request": json["request_id"]?.stringValue.map { HeadlessEvent.controlCancel(requestID: $0) }
        case "rate_limit_event": .rateLimit(json["rate_limit_info"] ?? .null)
        case "result": .result(TurnResult(json))
        default: nil
        }
        self = event ?? .unsupported(type: type, line: line)
    }
}

// MARK: - system

public struct SystemInit: Sendable, Equatable {
    public var sessionID: String?
    public var uuid: String?
    public var cwd: String?
    public var model: String?
    public var permissionMode: String?
    public var claudeCodeVersion: String?
    /// Commands and skills usable headless (feeds the command registry, docs/architecture/commands.md).
    public var slashCommands: [String]
    /// Commands that only work in the TUI (`terminalFallback`).
    public var terminalSlashCommands: [String]
    public var skills: [String]
    public var tools: [String]

    init(_ json: JSONValue) {
        func strings(_ key: String) -> [String] { json[key]?.arrayValue?.compactMap(\.stringValue) ?? [] }
        sessionID = json["session_id"]?.stringValue
        uuid = json["uuid"]?.stringValue
        cwd = json["cwd"]?.stringValue
        model = json["model"]?.stringValue
        permissionMode = json["permissionMode"]?.stringValue
        claudeCodeVersion = json["claude_code_version"]?.stringValue
        slashCommands = strings("slash_commands")
        terminalSlashCommands = strings("terminal_slash_commands")
        skills = strings("skills")
        tools = strings("tools")
    }
}

public struct SystemStatus: Sendable, Equatable {
    public var status: String?
    public var permissionMode: String?

    init(_ json: JSONValue) {
        status = json["status"]?.stringValue
        permissionMode = json["permissionMode"]?.stringValue
    }
}

public struct PermissionDenied: Sendable, Equatable {
    public var toolName: String?
    public var toolUseID: String?
    public var message: String?

    init(_ json: JSONValue) {
        toolName = json["tool_name"]?.stringValue
        toolUseID = json["tool_use_id"]?.stringValue
        message = json["message"]?.stringValue
    }
}

// MARK: - stream_event

/// A `stream_event` line. In-flight rows group deltas by `apiMessageID` (== JSONL `message.id`).
public struct StreamEvent: Sendable, Equatable {
    public var apiMessageID: String?
    public var uuid: String?
    public var parentToolUseID: String?
    /// The session's `thinking_display` (`updates` by default). Under `updates`, thinking with text is
    /// narration (cli-facts.md, "Narration").
    public var thinkingDisplay: String?
    public var kind: Kind

    public enum Kind: Sendable, Equatable {
        case messageStart
        /// `content_block_start`; `blockType` is `text`, `thinking`, `tool_use`, …
        case contentBlockStart(index: Int, blockType: String?)
        case textDelta(index: Int, text: String)
        case thinkingDelta(index: Int, thinking: String)
        /// Partial tool input JSON (`input_json_delta`).
        case inputJSONDelta(index: Int, partialJSON: String)
        case contentBlockStop(index: Int)
        case messageDelta(stopReason: String?)
        case messageStop
        /// Any other API event type, or a delta type we don't know.
        case other(type: String?)
    }

    init?(_ json: JSONValue) {
        guard let event = json["event"] else { return nil }
        uuid = json["uuid"]?.stringValue
        parentToolUseID = json["parent_tool_use_id"]?.stringValue
        thinkingDisplay = json["thinking_display"]?.stringValue
        apiMessageID = json["api_message_id"]?.stringValue ?? event["message"]?["id"]?.stringValue
        let index = event["index"]?.doubleValue.map { Int($0) } ?? 0
        let type = event["type"]?.stringValue
        switch type {
        case "message_start": kind = .messageStart
        case "content_block_start":
            kind = .contentBlockStart(index: index, blockType: event["content_block"]?["type"]?.stringValue)
        case "content_block_delta":
            let delta = event["delta"]
            switch delta?["type"]?.stringValue {
            case "text_delta": kind = .textDelta(index: index, text: delta?["text"]?.stringValue ?? "")
            case "thinking_delta":
                kind = .thinkingDelta(index: index, thinking: delta?["thinking"]?.stringValue ?? "")
            case "input_json_delta":
                kind = .inputJSONDelta(index: index, partialJSON: delta?["partial_json"]?.stringValue ?? "")
            default: kind = .other(type: delta?["type"]?.stringValue)
            }
        case "content_block_stop": kind = .contentBlockStop(index: index)
        case "message_delta": kind = .messageDelta(stopReason: event["delta"]?["stop_reason"]?.stringValue)
        case "message_stop": kind = .messageStop
        default: kind = .other(type: type)
        }
    }
}

// MARK: - assistant / user

/// An `assistant` or `user` stream line. `message` is the API message, kept raw for rendering.
public struct StreamMessage: Sendable, Equatable {
    public var uuid: String?
    /// `message.id` (`msg_…`) for assistant lines; matches `StreamEvent.apiMessageID`.
    public var messageID: String?
    public var parentToolUseID: String?
    public var sessionID: String?
    public var message: JSONValue
    /// The line's own `error` (beside `message`), e.g. `authentication_failed` on a synthetic reply when the
    /// Account isn't logged in (cli-facts, "Config folders and accounts").
    public var error: String?

    init?(_ json: JSONValue) {
        guard let message = json["message"] else { return nil }
        self.message = message
        error = json["error"]?.stringValue
        uuid = json["uuid"]?.stringValue
        messageID = message["id"]?.stringValue
        parentToolUseID = json["parent_tool_use_id"]?.stringValue
        sessionID = json["session_id"]?.stringValue
    }

    /// The content blocks (a string content becomes one text block).
    public var contentBlocks: [JSONValue] {
        switch message["content"] {
        case .array(let blocks): blocks
        case .string(let text): [.object(["type": .string("text"), "text": .string(text)])]
        default: []
        }
    }
}

// MARK: - control channel

/// A `control_request` from the CLI (ADR 0028).
public struct ControlRequest: Sendable, Equatable {
    public var requestID: String
    public var body: Body

    public enum Body: Sendable, Equatable {
        case canUseTool(ToolPermissionRequest)
        /// A subtype we don't handle. Not answered (see runners.md, open question).
        case other(subtype: String?, request: JSONValue)
    }

    init?(_ json: JSONValue) {
        guard let id = json["request_id"]?.stringValue, let request = json["request"] else { return nil }
        requestID = id
        let subtype = request["subtype"]?.stringValue
        body = subtype == "can_use_tool"
            ? .canUseTool(ToolPermissionRequest(requestID: id, request))
            : .other(subtype: subtype, request: request)
    }
}

/// `can_use_tool`: an approval, an AskUserQuestion, or a plan approval (ExitPlanMode). Answered with
/// `HeadlessRunner.respond(to:with:)`.
public struct ToolPermissionRequest: Sendable, Equatable, Identifiable {
    public var requestID: String
    public var toolName: String
    public var displayName: String?
    public var input: JSONValue
    /// The CLI's short description (for example the file name). There is no "reason" field (cli-facts).
    public var description: String?
    /// "This session" / "always" scopes (step 13).
    public var permissionSuggestions: [JSONValue]
    public var toolUseID: String?
    /// True for AskUserQuestion and ExitPlanMode.
    public var requiresUserInteraction: Bool
    /// What an MCP server asks for, when that's the request. Allowed with the fields' values as the input.
    public var form: MCPForm?
    /// Access asked for beyond the mode's, a line each ("Write to /path").
    public var access: [String] = []

    public var id: String { requestID }
    public static let questionTool = "AskUserQuestion"
    public var isQuestion: Bool { toolName == Self.questionTool }
    /// The plan it asks to approve, if that's the request.
    public var plan: ProposedPlan? { toolName == "ExitPlanMode" ? ProposedPlan(id: requestID, text: input["plan"]?.stringValue ?? "") : nil }

    /// A request of another harness, in the shape the approval card reads.
    init(requestID: String, toolName: String, input: JSONValue, description: String?, permissionSuggestions: [JSONValue] = []) {
        self.requestID = requestID
        self.toolName = toolName
        self.input = input
        self.description = description
        self.permissionSuggestions = permissionSuggestions
        requiresUserInteraction = false
    }

    /// A question's answers as a message, for an agent that asks without waiting for a result: nil when nothing was answered.
    /// Several questions go with their answers.
    public func answerMessage(_ decision: PermissionDecision) -> String? {
        guard isQuestion, case .allow(let input) = decision, let answers = input["answers"]?.objectValue else { return nil }
        let questions = (self.input["questions"]?.arrayValue ?? []).compactMap { $0["question"]?.stringValue }
        let given = questions.compactMap { q in answers[q]?.stringValue.map { (q, $0) } }
        guard !given.isEmpty else { return nil }
        return questions.count == 1 ? given[0].1 : given.map { "\($0.0)\n\($0.1)" }.joined(separator: "\n\n")
    }

    init(requestID: String, _ request: JSONValue) {
        self.requestID = requestID
        toolName = request["tool_name"]?.stringValue ?? ""
        displayName = request["display_name"]?.stringValue
        input = request["input"] ?? .object([:])
        description = request["description"]?.stringValue
        permissionSuggestions = request["permission_suggestions"]?.arrayValue ?? []
        toolUseID = request["tool_use_id"]?.stringValue
        requiresUserInteraction = request["requires_user_interaction"]?.boolValue ?? false
    }
}

/// `system/bridge_state` (probed 2026-11-28, cli-facts "Remote Control"): `ready` after enabling, `connected`
/// once the bridge is up (`recovered` after a reconnect), `failed` with `failure_kind` and `detail`.
public struct BridgeState: Sendable, Equatable {
    public var state: String
    public var detail: String?
    public var failureKind: String?

    public init(state: String, detail: String? = nil, failureKind: String? = nil) {
        self.state = state
        self.detail = detail
        self.failureKind = failureKind
    }

    init(_ json: JSONValue) {
        state = json["state"]?.stringValue ?? "unknown"
        detail = json["detail"]?.stringValue
        failureKind = json["failure_kind"]?.stringValue
    }
}

/// The reply to the `remote_control` control request: where the Session can be opened.
public struct RemoteControlLink: Sendable, Equatable {
    public var sessionURL: URL
    public var bridgeSessionID: String?

    public init?(_ json: JSONValue) {
        guard let url = json["session_url"]?.stringValue.flatMap(URL.init(string:)) else { return nil }
        sessionURL = url
        bridgeSessionID = json["bridge_session_id"]?.stringValue
    }
}

/// A `control_response` from the CLI.
public struct ControlResponse: Sendable, Equatable {
    public var requestID: String?
    /// `success` or `error`.
    public var subtype: String?
    public var response: JSONValue?
    public var error: String?

    init?(_ json: JSONValue) {
        guard let body = json["response"] else { return nil }
        requestID = body["request_id"]?.stringValue
        subtype = body["subtype"]?.stringValue
        response = body["response"]
        error = body["error"]?.stringValue
    }
}

// MARK: - result

public struct TurnResult: Sendable, Equatable {
    public var subtype: String?
    public var isError: Bool
    public var result: String?
    public var stopReason: String?
    public var sessionID: String?
    public var uuid: String?
    public var numTurns: Int?
    public var totalCostUSD: Double?
    public var usage: JSONValue?
    /// Context window per model (`model_usage_since_last_result[model].contextWindow`); the JSONL lacks it.
    public var contextWindows: [String: Int]

    /// A turn of another harness.
    init(subtype: String, isError: Bool, result: String?) {
        self.subtype = subtype
        self.isError = isError
        self.result = result
        contextWindows = [:]
    }

    init(_ json: JSONValue) {
        subtype = json["subtype"]?.stringValue
        isError = json["is_error"]?.boolValue ?? false
        result = json["result"]?.stringValue
        stopReason = json["stop_reason"]?.stringValue
        sessionID = json["session_id"]?.stringValue
        uuid = json["uuid"]?.stringValue
        numTurns = json["num_turns"]?.doubleValue.map { Int($0) }
        totalCostUSD = json["total_cost_usd"]?.doubleValue
        usage = json["usage"]
        contextWindows = (json["model_usage_since_last_result"]?.objectValue ?? [:])
            .compactMapValues { $0["contextWindow"]?.doubleValue.map { Int($0) } }
    }
}
