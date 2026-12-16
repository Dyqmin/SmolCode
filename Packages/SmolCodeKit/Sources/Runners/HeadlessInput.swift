import AppCore
import Foundation

/// The app's answer to a `can_use_tool` request (ADR 0028).
public enum PermissionDecision: Sendable, Equatable {
    /// Run the tool with this input (usually the request's input, unchanged).
    case allow(updatedInput: JSONValue)
    /// Run it and apply permission updates, normally the request's own `permission_suggestions` (for example
    /// `setMode acceptEdits` with destination `session` = "allow for this session"). Verified 2.1.332
    /// (cli-facts, "Headless control channel").
    case allowAndUpdate(updatedInput: JSONValue, permissions: [JSONValue])
    /// Don't run it; the message becomes the tool result (`is_error: true`).
    case deny(message: String)

    /// Allow with the request's input unchanged.
    public static func allow(_ request: ToolPermissionRequest) -> PermissionDecision {
        .allow(updatedInput: request.input)
    }

    /// Allow and apply the CLI's suggested permission updates whose destination is `destination`.
    public static func allow(_ request: ToolPermissionRequest, rememberingFor destination: String) -> PermissionDecision {
        let updates = request.permissionSuggestions.filter { $0["destination"]?.stringValue == destination }
        return .allowAndUpdate(updatedInput: request.input, permissions: updates)
    }

    /// AskUserQuestion: allow with `updatedInput.answers = {"<question>": "<answer>"}`. Allowing without
    /// answers makes the CLI report "The user did not answer the questions."
    public static func answer(_ request: ToolPermissionRequest, answers: [String: String]) -> PermissionDecision {
        var input = request.input.objectValue ?? [:]
        input["answers"] = .object(answers.mapValues(JSONValue.string))
        return .allow(updatedInput: .object(input))
    }
}

/// One stdin line for `claude -p --input-format stream-json` (cli-facts, "Headless control channel").
public enum HeadlessInput: Sendable, Equatable {
    /// `{"type":"user","message":{"role":"user","content":"…"}}`; with images, `content` is the image blocks
    /// then a text block (the desktop app's order; cli-facts, "Images in prompts").
    case userMessage(String, images: [PromptImage] = [])
    /// `{"type":"control_request","request_id":"…","request":{"subtype":"interrupt"}}`
    case interrupt(requestID: String)
    /// `{"type":"control_response","response":{"subtype":"success","request_id":"…","response":{…}}}`
    case permissionResponse(requestID: String, PermissionDecision)
    /// Any other control request the app sends (`set_model`, `get_context_usage`, …):
    /// `{"type":"control_request","request_id":"…","request":{"subtype":"…", …fields}}`
    case control(requestID: String, subtype: String, fields: [String: JSONValue])
    /// The app's answer to a control request other than `can_use_tool` (an App tool's `mcp_message`, ADR 0142):
    /// `{"type":"control_response","response":{"subtype":"success","request_id":"…","response":{…}}}`
    case controlSuccess(requestID: String, response: JSONValue)

    public var json: JSONValue {
        switch self {
        case .control(let id, let subtype, let fields):
            var request = fields
            request["subtype"] = .string(subtype)
            return ["type": "control_request", "request_id": .string(id), "request": .object(request)]
        case .controlSuccess(let id, let response):
            return ["type": "control_response",
                    "response": ["subtype": "success", "request_id": .string(id), "response": response]]
        case .userMessage(let text, let images) where images.isEmpty:
            return ["type": "user", "message": ["role": "user", "content": .string(text)]]
        case .userMessage(let text, let images):
            var blocks: [JSONValue] = images.map {
                ["type": "image",
                 "source": ["type": "base64", "media_type": .string($0.mediaType), "data": .string($0.data.base64EncodedString())]]
            }
            if !text.isEmpty { blocks.append(["type": "text", "text": .string(text)]) }
            return ["type": "user", "message": ["role": "user", "content": .array(blocks)]]
        case .interrupt(let id):
            return ["type": "control_request", "request_id": .string(id), "request": ["subtype": "interrupt"]]
        case .permissionResponse(let id, let decision):
            let body: JSONValue = switch decision {
            case .allow(let input): ["behavior": "allow", "updatedInput": input]
            case .allowAndUpdate(let input, let updates):
                ["behavior": "allow", "updatedInput": input, "updatedPermissions": .array(updates)]
            case .deny(let message): ["behavior": "deny", "message": .string(message)]
            }
            return ["type": "control_response",
                    "response": ["subtype": "success", "request_id": .string(id), "response": body]]
        }
    }

    /// One line of JSON, without the trailing newline. JSON escaping keeps it on one line.
    public func encodedLine() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(json), as: UTF8.self)
    }
}
