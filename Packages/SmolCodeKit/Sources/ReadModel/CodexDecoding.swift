import AppCore
import Foundation

/// Which harness wrote a transcript file, and so how its lines are read.
public enum TranscriptFormat: Sendable, Equatable {
    case claudeCode
    /// A Codex "rollout": `~/.codex/sessions/YYYY/MM/DD/rollout-<time>-<thread id>.jsonl`.
    case codex

    /// How to read a file, by its name: Codex's start with `rollout-`, Claude Code's are the bare Session ID. Which harness a
    /// Session has is stored in the index (ADR 0213).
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
    /// Lines with nothing to show: read for their cwd and time only.
    private static let quiet: Set<String> = ["session_meta", "compacted"]
    private let json = JSONDecoder()
    /// The conversation's own threads; empty: not known.
    var threads: Set<String> = []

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
                          cwd: payload["cwd"]?.stringValue, gitBranch: payload["git"]?["branch"]?.stringValue, entrypoint: nil, version: payload["cli_version"]?.stringValue,
                          isSidechain: false, isMeta: false, isCompactSummary: false, messageID: nil, model: payload["model"]?.stringValue,
                          usage: nil, title: nil, promptText: nil, isToolResult: false, promptSource: nil, lastPrompt: nil,
                          relocatedCwd: nil)
        }
        func quiet() -> Parsed {
            let m = meta("codex:" + type)
            return Parsed(metadata: [m], entry: .event(m))
        }
        if type == "turn_context" {
            var m = meta("codex:" + type)
            m.effort = payload["effort"]?.stringValue
            return Parsed(metadata: [m], entry: .event(m))
        }
        if Self.quiet.contains(type) { return quiet() }
        guard type == "event_msg" else { return nil }
        switch payload["type"]?.stringValue {
        // A review's reviewer writes here under its own thread ID. What it was told isn't the user's.
        case "item_completed" where payload["item"]?["type"]?.stringValue == "UserMessage"
            && !threads.isEmpty && payload["thread_id"]?.stringValue.map(threads.contains) == false:
            return quiet()
        case "item_completed":
            return item(payload["item"] ?? .null, meta: { meta($0, subtype: $1, id: $2) })
        case "turn_aborted" where payload["reason"]?.stringValue == "interrupted":
            // The outline knows a stopped turn by the marker Claude Code writes.
            var m = meta("user")
            m.promptText = "[Request interrupted by user]"
            return Parsed(metadata: [m], entry: .userPrompt(m, text: m.promptText!))
        case "thread_goal_updated" where payload["goal"]?["status"]?.stringValue == "active":
            // Codex shows the goal's turns no prompt: the command stands for it.
            let objective = payload["goal"]?["objective"]?.stringValue ?? ""
            var m = meta("user")
            m.promptText = "/goal " + objective
            m.goal = .active(id: "\(payload["goal"]?["createdAt"]?.doubleValue ?? 0)", objective: objective)
            return Parsed(metadata: [m], entry: .userPrompt(m, text: m.promptText!))
        case "task_started" where payload["turn_attribution"]?["turn_trigger"]?.stringValue == "goal":
            var m = meta("codex:" + type)
            m.goal = .turn
            return Parsed(metadata: [m], entry: .event(m))
        case "token_count":
            var m = meta("codex:" + type)
            // The whole last call. Its parts won't do: after a compaction only the total is filled, with Codex's estimate.
            if let info = payload["info"], let tokens = info["last_token_usage"]?["total_tokens"]?.doubleValue, tokens > 0,
               let window = info["model_context_window"]?.doubleValue, window > 0 {
                m.contextFill = ContextFill(tokens: Int(tokens), window: Int(window))
            }
            return Parsed(metadata: [m], entry: .event(m))
        default:
            return quiet()  // task_started, task_complete, thread_settings_applied, …
        }
    }

    // MARK: Items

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
        func tool(_ calls: [CodexItem.Call] = CodexItem.calls(item), result text: String, failed: Bool) -> Parsed {
            let ids = calls.indices.map { calls.count == 1 ? id : "\(id)#\($0)" }
            var call = message(zip(ids, calls).map { .toolUse(id: $0, name: $1.name, input: $1.input) })
            for i in calls.indices {
                call.metadata[0].blocks[i].toolKind = calls[i].kind
                // The result is known here, so a refused call leaves no status.
                if !failed, NextSteps.isNextStepTool(calls[i].name) { call.metadata[0].blocks[i].nextStep = NextSteps.head(input: calls[i].input) }
            }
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
            // What the app put in front for the agent only (notes of nested Sessions) isn't the user's text.
            let text = parts.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
            m.promptText = SystemReminders.strip(text) ?? ""
            m.opensSideChat = SideChatMarker.opens(text)
            m.blocks = parts.filter { PromptImages.isCodexImage($0["type"]?.stringValue) }.map { _ in BlockHead(type: "image", isError: false) }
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
            // Stopped, or refused by the user, is no failure: the rows know both by the text Claude Code writes.
            let stopped = failed && item["exit_code"]?.doubleValue == -1
            let refused = status == "declined"
            let output = item["aggregated_output"]?.stringValue ?? ""
            var parsed = tool(result: stopped ? Interruption.stoppedResult : refused ? Interruption.rejectionPrefix : output, failed: failed)
            if !failed { parsed.metadata[0].pullRequest = PullRequests.created(by: CodexItem.script(item["command"] ?? .null), output: output) }
            return parsed
        case "FileChange":
            let calls = CodexItem.calls(item)
            return calls.isEmpty ? nil : tool(calls, result: (failed ? item["stderr"] : item["stdout"])?.stringValue ?? "", failed: failed)
        case "DynamicToolCall":
            return tool(result: Self.text(item["content_items"]), failed: failed)
        case "McpToolCall":
            return tool(result: item["error"]?["message"]?.stringValue ?? Self.text(item["result"]?["content"]), failed: failed)
        case "EnteredReviewMode":
            var m = meta("user", nil, id)
            m.promptText = Self.reviewPrompt(item["target"] ?? .null)
            return Parsed(metadata: [m], entry: .userPrompt(m, text: m.promptText!))
        case "ExitedReviewMode":  // the reply after it says the same
            let m = meta("codex:review", nil, id)
            return Parsed(metadata: [m], entry: .event(m))
        case "ContextCompaction":
            let m = meta("system", "compact_boundary", id)
            return Parsed(metadata: [m], entry: .system(m, SystemEvent(subtype: "compact_boundary", content: nil, compact: nil)))
        default:
            return tool(result: "", failed: failed)
        }
    }

    /// The command that asks for this review.
    private static func reviewPrompt(_ target: JSONValue) -> String {
        let what: String? = switch target["type"]?.stringValue {
        case "custom": target["instructions"]?.stringValue
        case "baseBranch": target["branch"]?.stringValue.map { "against \($0)" }
        case "commit": target["sha"]?.stringValue.map { "commit \($0.count == 40 ? String($0.prefix(10)) : $0)" }
        default: nil
        }
        return ["/review", what].compactMap(\.self).joined(separator: " ")
    }

    private static func text(_ parts: JSONValue?) -> String {
        (parts?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    }
}
