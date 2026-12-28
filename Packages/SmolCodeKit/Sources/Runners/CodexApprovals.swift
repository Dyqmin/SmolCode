import AppCore
import Foundation

/// What Codex asks the user: its requests as the card shows them, the answer each kind takes, and those still waiting (codex-facts.md).
struct CodexApprovals {
    enum Kind {
        case approval, mcpCall, form, link
        /// The question IDs, by question.
        case questions([String: String])
        /// The permissions asked for.
        case permissions(JSONValue)
    }
    enum Reading {
        case ask(ToolPermissionRequest, Kind)
        /// Nothing the card can show: the answer to send, and what was asked for.
        case refuse([String: JSONValue], String)
    }

    /// By the JSON-RPC ID's text.
    private var waiting: [String: (id: JSONValue, kind: Kind)] = [:]

    var isEmpty: Bool { waiting.isEmpty }
    var keys: [String] { Array(waiting.keys) }

    mutating func add(_ request: ToolPermissionRequest, id: JSONValue, _ kind: Kind) { waiting[request.requestID] = (id, kind) }
    /// Says whether it was waiting.
    @discardableResult
    mutating func remove(_ key: String) -> Bool { waiting.removeValue(forKey: key) != nil }

    /// The message that answers it; nil when it isn't waiting.
    func answer(to key: String, _ decision: PermissionDecision) -> JSONValue? {
        waiting[key].map { ["id": $0.id, "result": Self.result($0.kind, decision)] }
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

    static func key(_ id: JSONValue) -> String {
        switch id {
        case .string(let s): "codex-" + s
        case .number(let n): "codex-\(Int(n))"
        default: "codex-?"
        }
    }

    // MARK: Requests

    /// `patch`: the item of a patch, by its ID, as the request for it doesn't say what it changes.
    static func read(_ method: String, id: JSONValue, _ params: JSONValue, patch: (String) -> JSONValue?) -> Reading {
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
            return .ask(ToolPermissionRequest(requestID: key(id), toolName: call.name, input: call.input, description: reason,
                                              permissionSuggestions: offered?.contains("acceptForSession") == true ? session : []), .approval)
        case "item/fileChange/requestApproval":
            let calls = params["itemId"]?.stringValue.flatMap(patch).map(CodexItem.calls) ?? []
            // One file shows as its edit; several, or a change that isn't known, as what there is to show.
            let input: JSONValue = calls.count == 1 ? calls[0].input : ["files": .array(calls.map(\.input))]
            var request = ToolPermissionRequest(requestID: key(id), toolName: calls.count == 1 ? calls[0].name : "Edit files", input: input,
                                                description: params["reason"]?.stringValue, permissionSuggestions: session)
            // More than the patch: Codex asks to write anywhere in that folder.
            if let root = params["grantRoot"], root != .null {
                request.access = ["Write to \(root.stringValue ?? raw(root)) for the rest of the Session"]
            }
            return .ask(request, .approval)
        case "item/permissions/requestApproval":
            // Without the `null`s: the answer's type has no place for them.
            let asked = (params["permissions"]?.objectValue ?? [:]).filter { $0.value != .null }
            var request = ToolPermissionRequest(requestID: key(id), toolName: "request_permissions", input: .object(asked),
                                                description: params["reason"]?.stringValue, permissionSuggestions: session)
            request.displayName = "more access"
            request.access = access(asked)
            return .ask(request, .permissions(.object(asked)))
        case "item/tool/requestUserInput":
            let questions = params["questions"]?.arrayValue ?? []
            let ids = questions.compactMap { q in q["question"]?.stringValue.flatMap { text in q["id"]?.stringValue.map { (text, $0) } } }
            return .ask(ToolPermissionRequest(requestID: key(id), toolName: ToolPermissionRequest.questionTool, input: ["questions": .array(questions)],
                                              description: nil), .questions(Dictionary(ids) { first, _ in first }))
        case "mcpServer/elicitation/request":
            if let request = mcpCall(params, key: key(id), session: session) { return .ask(request, .mcpCall) }
            // An approval of a kind that isn't known mustn't pass for a server's own form.
            if params["_meta"]?["codex_approval_kind"] == nil, let server = params["serverName"]?.stringValue,
               let form = MCPForm(server: server, params) {
                var request = ToolPermissionRequest(requestID: key(id), toolName: "elicitation", input: .object([:]), description: nil)
                request.form = form
                return .ask(request, form.url == nil ? .form : .link)
            }
            return .refuse(["result": ["action": "cancel", "content": .null, "_meta": .null]], "input for an MCP server")
        default:
            return .refuse(["error": ["code": -32601, "message": "not supported by this client"]], method)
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

    private static func raw(_ value: JSONValue) -> String { (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "?" }

    /// The access asked for, in words; what isn't known is shown as it came, so nothing is granted unseen.
    private static func access(_ asked: [String: JSONValue]) -> [String] {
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
    static func question(_ item: JSONValue, id: String) -> ToolPermissionRequest? {
        guard item["delivery"] == "async", let asked = item["questions"]?.arrayValue, !asked.isEmpty else { return nil }
        let questions = asked.map { q -> JSONValue in
            ["question": q["title"] ?? "", "options": .array((q["options"]?.arrayValue ?? []).map { ["label": $0] })]
        }
        return ToolPermissionRequest(requestID: "codex-question-" + id, toolName: ToolPermissionRequest.questionTool,
                                     input: ["questions": .array(questions)], description: nil)
    }
}
