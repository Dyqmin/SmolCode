import AppCore
import Foundation

/// A tool the app serves to its headless Sessions (App tool, ADR 0142): carried as an SDK MCP server over the
/// stream-json control channel, so it needs no process or port of its own (cli-facts, "MCP servers hosted by the
/// app"). The handler only answers; what the user sees is drawn from the JSONL `tool_use` (principle 3).
public struct AppTool: Sendable {
    /// How a call is approved.
    public enum Approval: Sendable, Equatable {
        /// Shows something and changes nothing: allowed by an `--allowedTools` rule, so no card.
        case automatic
        /// Acts on something: goes through the approval card like any tool.
        case ask
    }

    public var name: String
    public var description: String
    public var inputSchema: JSONValue
    /// Loaded up front, not behind ToolSearch (`_meta["anthropic/alwaysLoad"]`): a tool the model must call
    /// unprompted has to be in its tool list.
    public var alwaysLoad: Bool
    public var approval: Approval
    /// The call's arguments → the text returned as the tool result, and whether it's an error.
    public var handler: @Sendable (JSONValue) -> (text: String, isError: Bool)

    public init(name: String, description: String, inputSchema: JSONValue, alwaysLoad: Bool = false,
                approval: Approval, handler: @escaping @Sendable (JSONValue) -> (text: String, isError: Bool)) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.alwaysLoad = alwaysLoad
        self.approval = approval
        self.handler = handler
    }
}

/// One group of App tools, served as one MCP server (`<app>_<group>`), so a group can be switched off whole.
public struct AppToolServer: Sendable {
    public var group: String
    public var tools: [AppTool]
    public var name: String { AppToolNames.server(group) }

    public init(group: String, tools: [AppTool]) {
        self.group = group
        self.tools = tools
    }
}

/// The App tool servers a Session's process is given (principle 6: adding a tool is adding an entry).
public struct AppToolRegistry: Sendable {
    public var servers: [AppToolServer]

    public init(servers: [AppToolServer]) { self.servers = servers }

    public var isEmpty: Bool { servers.allSatisfy { $0.tools.isEmpty } }

    /// The inline `--mcp-config` value declaring every server as `type: sdk`.
    public var mcpConfig: String {
        let servers = Dictionary(uniqueKeysWithValues: servers.map {
            ($0.name, JSONValue.object(["type": "sdk", "name": .string($0.name)]))
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(JSONValue.object(["mcpServers": .object(servers)]))) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Permission rules (`mcp__server__tool`) of the tools allowed without a card.
    public var automaticRules: [String] {
        servers.flatMap { s in s.tools.filter { $0.approval == .automatic }.map { AppToolNames.tool(s.group, $0.name) } }
    }

    func tool(_ server: String, _ name: String) -> AppTool? {
        servers.first { $0.name == server }?.tools.first { $0.name == name }
    }

    /// Whether `toolName` (`mcp__server__tool`) is one of these tools and is approved automatically.
    public func isAutomatic(_ toolName: String) -> Bool {
        servers.contains { s in s.tools.contains { $0.approval == .automatic && AppToolNames.tool(s.group, $0.name) == toolName } }
    }

    /// The JSON-RPC answer to one message the CLI sent to `server` (`mcp_message`). Always an answer, an error
    /// when it has to be: the CLI's behavior without one is unprobed (ADR 0142). Notifications get an empty one.
    public func respond(server: String, message: JSONValue) -> JSONValue {
        let id = message["id"] ?? .number(0)
        func result(_ r: JSONValue) -> JSONValue { ["jsonrpc": "2.0", "id": id, "result": r] }
        func error(_ code: Int, _ text: String) -> JSONValue {
            ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(text)]]
        }
        guard let s = servers.first(where: { $0.name == server }) else { return error(-32601, "No server \(server)") }
        switch message["method"]?.stringValue {
        case "initialize":
            let version = message["params"]?["protocolVersion"]?.stringValue ?? "2025-06-18"
            return result(["protocolVersion": .string(version), "capabilities": ["tools": [:]],
                           "serverInfo": ["name": .string(s.name), "version": "1"]])
        case "tools/list":
            return result(["tools": .array(s.tools.map { t in
                var entry: [String: JSONValue] = ["name": .string(t.name), "description": .string(t.description),
                                                  "inputSchema": t.inputSchema]
                if t.alwaysLoad { entry["_meta"] = ["anthropic/alwaysLoad": true] }
                return .object(entry)
            })])
        case "tools/call":
            let name = message["params"]?["name"]?.stringValue ?? ""
            guard let tool = tool(server, name) else { return error(-32602, "No tool \(name)") }
            let (text, isError) = tool.handler(message["params"]?["arguments"] ?? .object([:]))
            return result(["content": [["type": "text", "text": .string(text)]], "isError": .bool(isError)])
        case "ping":
            return result([:])
        case let method?:
            return message["id"] == nil ? result([:]) : error(-32601, "Unknown method \(method)")
        case nil:
            return result([:])
        }
    }
}

extension AppToolRegistry {
    /// The App tools this app serves. `nextStep`: `wrap_up`, the Next step card (ADR 0142).
    public static func standard(nextStep: Bool) -> AppToolRegistry {
        AppToolRegistry(servers: nextStep ? [AppToolServer(group: "turn", tools: [.wrapUp])] : [])
    }
}

extension AppTool {
    /// The Next step card (ADRs 0142, 0143): what the turn did and, when the next move is the user's, one
    /// question with answers to click. Shaped like the desktop app's `wrap_up`, in our own words. Probed: told
    /// to call it right before the closing message, the model did (cli-facts, "MCP servers hosted by the app").
    public static let wrapUp = AppTool(
        name: "wrap_up",
        description: """
            Shows the user a short note at the end of your turn: what you did and, if the next move is theirs, \
            one question with reply buttons. Call it once per turn that did real work (changed files, ran \
            commands, investigated something), right before your closing message, then write that message and \
            stop. Skip it for quick answers and conversation. recap: 1-3 plain sentences, what changed, what you \
            checked, what you didn't. ask: one short question, only when you need the user's decision. answers: \
            1-2 short replies to ask (1-3 words), your recommendation first; a click sends the label as the \
            user's message. blocked: true only when you cannot go on without their answer.
            """,
        inputSchema: [
            "type": "object", "required": ["recap"], "additionalProperties": false,
            "properties": [
                "recap": ["type": "string", "maxLength": 300],
                "ask": ["type": "string", "maxLength": 100],
                "answers": ["type": "array", "maxItems": 2, "items": ["type": "string", "maxLength": 40]],
                "blocked": ["type": "boolean"],
            ],
        ],
        alwaysLoad: true,
        approval: .automatic,
        // The model doesn't always call it before its reply: told to "write your closing message" after one it
        // had already written, it wrote the reply twice (Haiku, 2026-12-09). So the answer covers both orders.
        handler: { _ in ("Shown to the user. If your reply is already written above, end your turn now without "
                         + "another message. If not, write it now, briefly, without repeating the recap. Don't "
                         + "call wrap_up again this turn.", false) })
}
