import AppCore
import Foundation

/// The app's answer to a `can_use_tool` request (ADR 0028).
public enum PermissionDecision: Sendable, Equatable {
    /// Run the tool with this input (usually the request's input, unchanged).
    case allow(updatedInput: JSONValue)
    /// Don't run it; the message becomes the tool result (`is_error: true`).
    case deny(message: String)

    /// Allow with the request's input unchanged.
    public static func allow(_ request: ToolPermissionRequest) -> PermissionDecision {
        .allow(updatedInput: request.input)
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
    /// `{"type":"user","message":{"role":"user","content":"…"}}`
    case userMessage(String)
    /// `{"type":"control_request","request_id":"…","request":{"subtype":"interrupt"}}`
    case interrupt(requestID: String)
    /// `{"type":"control_response","response":{"subtype":"success","request_id":"…","response":{…}}}`
    case permissionResponse(requestID: String, PermissionDecision)

    public var json: JSONValue {
        switch self {
        case .userMessage(let text):
            return ["type": "user", "message": ["role": "user", "content": .string(text)]]
        case .interrupt(let id):
            return ["type": "control_request", "request_id": .string(id), "request": ["subtype": "interrupt"]]
        case .permissionResponse(let id, let decision):
            let body: JSONValue = switch decision {
            case .allow(let input): ["behavior": "allow", "updatedInput": input]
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
