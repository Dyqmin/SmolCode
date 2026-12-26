import AppCore
import Foundation

/// Which harness wrote a transcript file, and so how its lines are read.
public enum TranscriptFormat: Sendable, Equatable {
    case claudeCode
    /// A Codex "rollout": `~/.codex/sessions/YYYY/MM/DD/rollout-<time>-<thread id>.jsonl`.
    case codex

    /// By file name: Codex's start with `rollout-`, Claude Code's are the bare Session ID. Enough for the trial; a
    /// Session in the index would carry its harness.
    public static func of(_ url: URL) -> TranscriptFormat {
        url.lastPathComponent.hasPrefix("rollout-") ? .codex : .claudeCode
    }
}

/// Reads Codex rollout lines (codex-cli 0.180.0, paginated history; codex-facts.md) as the entries the outline and the
/// rows already understand. What the user sees comes from `event_msg` / `item_completed` lines: one per finished item,
/// with the same ID as the live `item/completed` event. `response_item` lines are the model's own input and output,
/// the same things again, and are skipped unread.
///
/// Codex writes a tool call and its result as one line. It becomes two metadata entries at the same offset, and
/// `entry` / `result` read the line's two sides.
struct CodexDecoder {
    static let skipped: Set<String> = ["response_item", "world_state", "token_usage_record"]
    /// Lines with nothing to show: read for their cwd, model and time only.
    private static let quiet: Set<String> = ["session_meta", "turn_context", "compacted"]
    private let json = JSONDecoder()

    // MARK: The reader's three questions

    func metadata(_ line: Line) -> EntryDecoder.Outcome<[EntryMetadata]> {
        guard let parsed = parse(line) else { return .unsupported(UnsupportedLine(offset: line.offset, length: line.length, type: line.type)) }
        return .decoded(parsed.metadata)
    }

    /// The line as shown: a prompt, a reply, or a tool call without its result.
    func entry(_ line: Line) -> TranscriptEntry {
        parse(line)?.entry ?? .unsupported(UnsupportedLine(offset: line.offset, length: line.length, type: line.type))
    }

    /// A tool line's result side; nil for any other line.
    func result(_ line: Line) -> TranscriptEntry? { parse(line)?.result }

    // MARK: Lines

    private struct Parsed {
        var metadata: [EntryMetadata]
        var entry: TranscriptEntry
        var result: TranscriptEntry?
    }

    private func parse(_ line: Line) -> Parsed? {
        guard let bytes = line.bytes, let root = try? json.decode(JSONValue.self, from: bytes), let type = root["type"]?.stringValue
        else { return nil }
        let payload = root["payload"] ?? .null
        let time = EntryDecoder.parseDate(root["timestamp"]?.stringValue)
        func meta(_ type: String, subtype: String? = nil, id: String? = nil) -> EntryMetadata {
            EntryMetadata(offset: line.offset, length: line.length, type: type, subtype: subtype, uuid: id, parentUuid: nil,
                          timestamp: time, sessionID: payload["thread_id"]?.stringValue ?? payload["id"]?.stringValue,
                          cwd: payload["cwd"]?.stringValue, gitBranch: nil, entrypoint: nil, version: payload["cli_version"]?.stringValue,
                          isSidechain: false, isMeta: false, isCompactSummary: false, messageID: nil, model: payload["model"]?.stringValue,
                          usage: nil, title: nil, promptText: nil, isToolResult: false, promptSource: nil, lastPrompt: nil,
                          relocatedCwd: nil)
        }
        func quiet() -> Parsed {
            let m = meta("codex:" + type)
            return Parsed(metadata: [m], entry: .event(m))
        }
        if Self.quiet.contains(type) { return quiet() }
        guard type == "event_msg" else { return nil }
        switch payload["type"]?.stringValue {
        case "item_completed":
            return item(payload["item"] ?? .null, meta: { meta($0, subtype: $1, id: $2) })
        case "turn_aborted" where payload["reason"]?.stringValue == "interrupted":
            // The outline knows a stopped turn by the marker Claude Code writes.
            var m = meta("user")
            m.promptText = "[Request interrupted by user]"
            return Parsed(metadata: [m], entry: .userPrompt(m, text: m.promptText!))
        default:
            return quiet()  // task_started, task_complete, token_count, thread_settings_applied, …
        }
    }

    // MARK: Items

    /// One tool use as the rows read it: what they call it, what it does, and its input.
    private struct Call {
        var name: String
        var kind: ToolKind
        var input: JSONValue
    }

    private func item(_ item: JSONValue, meta: (String, String?, String?) -> EntryMetadata) -> Parsed? {
        guard let type = item["type"]?.stringValue else { return nil }
        let id = item["id"]?.stringValue ?? ""

        func message(_ blocks: [ContentBlock]) -> Parsed {
            var m = meta("assistant", nil, id)
            m.messageID = id
            m.blocks = blocks.map { b in
                switch b {
                case .text(let t): BlockHead(type: "text", isError: false, textLength: t.utf8.count)
                case .thinking(let t): BlockHead(type: "thinking", isError: false, isEmptyThinking: t.isEmpty, textLength: t.utf8.count)
                case .toolUse(let id, let name, _): BlockHead(type: "tool_use", toolName: name, toolUseID: id, isError: false)
                case .unsupported(let type): BlockHead(type: type ?? "?", isError: false)
                }
            }
            return Parsed(metadata: [m], entry: .assistant(m, blocks))
        }

        /// Several calls in one line (a patch of several files) are numbered; they share the line's result.
        func tool(_ calls: [Call], result text: String, failed: Bool) -> Parsed {
            let ids = calls.indices.map { calls.count == 1 ? id : "\(id)#\($0)" }
            var call = message(zip(ids, calls).map { .toolUse(id: $0, name: $1.name, input: $1.input) })
            for i in calls.indices { call.metadata[0].blocks[i].toolKind = calls[i].kind }
            var m = meta("user", nil, id + "#result")
            m.isToolResult = true
            m.blocks = ids.map { BlockHead(type: "tool_result", toolUseID: $0, isError: failed) }
            call.metadata.append(m)
            call.result = .toolResults(m, ids.map { ToolResult(toolUseID: $0, text: text, isError: failed) })
            return call
        }

        let status = item["status"]?.stringValue
        let failed = status == "failed" || status == "declined" || item["success"]?.boolValue == false

        switch type {
        case "UserMessage":
            let parts = item["content"]?.arrayValue ?? []
            var m = meta("user", nil, id)
            m.promptText = parts.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
            return Parsed(metadata: [m], entry: .userPrompt(m, text: m.promptText!))
        case "AgentMessage":
            return message((item["content"]?.arrayValue ?? []).map { part in
                part["text"]?.stringValue.map(ContentBlock.text) ?? .unsupported(type: part["type"]?.stringValue)
            })
        case "Plan":
            return message([.text(item["text"]?.stringValue ?? "")])
        case "Reasoning":
            let summary = (item["summary_text"] ?? item["summary"])?.arrayValue?.compactMap(\.stringValue) ?? []
            return message([.thinking(summary.joined(separator: "\n\n"))])
        case "CommandExecution":
            return tool([Self.command(item)], result: item["aggregated_output"]?.stringValue ?? "", failed: failed)
        case "FileChange":
            let calls = (item["changes"]?.objectValue ?? [:]).sorted { $0.key < $1.key }.map { Self.change(path: $0.key, $0.value) }
            let output = failed ? item["stderr"]?.stringValue : item["stdout"]?.stringValue
            return calls.isEmpty ? nil : tool(calls, result: output ?? "", failed: failed)
        case "DynamicToolCall":
            let text = (item["content_items"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
            return tool([Call(name: item["tool"]?.stringValue ?? "tool", kind: .other, input: item["arguments"] ?? .null)],
                        result: text, failed: failed)
        case "McpToolCall":
            let name = "mcp__\(item["server"]?.stringValue ?? "?")__\(item["tool"]?.stringValue ?? "?")"
            let result = (item["result"]?["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
            return tool([Call(name: name, kind: .other, input: item["arguments"] ?? .null)],
                        result: item["error"]?["message"]?.stringValue ?? result, failed: failed)
        case "ContextCompaction":
            let m = meta("system", "compact_boundary", id)
            return Parsed(metadata: [m], entry: .system(m, SystemEvent(subtype: "compact_boundary", content: nil, compact: nil)))
        default:
            // An item this build doesn't know shows as a step under its own name, like an unknown Claude tool.
            return tool([Call(name: type, kind: .other, input: item)], result: "", failed: failed)
        }
    }

    /// Codex reads and searches with shell commands, and says what each one does (`parsed_cmd`). A command is a read or a
    /// search only when all its parts are.
    private static func command(_ item: JSONValue) -> Call {
        let argv = (item["command"]?.arrayValue ?? []).compactMap(\.stringValue)
        // `/bin/zsh -lc '<script>'`: the script is what the model wrote.
        let script = argv.count == 3 && argv[1].hasPrefix("-") && argv[1].hasSuffix("c") ? argv[2] : argv.joined(separator: " ")
        let actions = item["parsed_cmd"]?.arrayValue ?? []
        let types = Set(actions.map { $0["type"]?.stringValue ?? "unknown" })
        if types == ["read"] {
            let names = actions.compactMap { $0["name"]?.stringValue ?? $0["path"]?.stringValue }
            return Call(name: "Read", kind: .read, input: ["file_path": .string(names.joined(separator: ", "))])
        }
        if !types.isEmpty, types.isSubset(of: ["read", "search", "list_files", "listFiles"]) {
            return Call(name: "Search", kind: .search, input: ["command": .string(script)])
        }
        return Call(name: "Shell", kind: .execute, input: ["command": .string(script)])
    }

    /// One file of a patch, in the input shape the app's diffs read (`FileChanges.edits`): a new file is a `Write`, a
    /// changed one a `MultiEdit` with one edit per hunk.
    private static func change(path: String, _ change: JSONValue) -> Call {
        let target = change["move_path"]?.stringValue ?? path
        switch change["type"]?.stringValue {
        case "add":
            return Call(name: "Write", kind: .edit, input: ["file_path": .string(path), "content": change["content"] ?? ""])
        case "delete":
            return Call(name: "Edit", kind: .delete,
                        input: ["file_path": .string(path), "old_string": change["content"] ?? "", "new_string": ""])
        default:
            let edits = hunks(change["unified_diff"]?.stringValue ?? "").map { hunk -> JSONValue in
                ["old_string": .string(hunk.old), "new_string": .string(hunk.new)]
            }
            return Call(name: "MultiEdit", kind: .edit, input: ["file_path": .string(target), "edits": .array(edits)])
        }
    }

    /// The text before and after each hunk of a unified diff (without file headers, as Codex writes it).
    static func hunks(_ diff: String) -> [(old: String, new: String)] {
        var out: [(old: [Substring], new: [Substring])] = []
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("@@") { out.append(([], [])); continue }
            guard !out.isEmpty, let mark = line.first else { continue }
            switch mark {
            case "-": out[out.count - 1].old.append(line.dropFirst())
            case "+": out[out.count - 1].new.append(line.dropFirst())
            case " ":
                out[out.count - 1].old.append(line.dropFirst())
                out[out.count - 1].new.append(line.dropFirst())
            default: break  // "\ No newline at end of file"
            }
        }
        return out.map { ($0.old.joined(separator: "\n"), $0.new.joined(separator: "\n")) }
    }
}
