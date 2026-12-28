import AppCore
import Foundation

/// Entry types the CLI writes as of 2.1.332 (cli-facts.md, "JSONL entries"). Anything else is unsupported.
enum KnownEntryType {
    static let skippedAlways: Set<String> = ["api-request", "api-request-blob", "api-request-shape"]
    static let skippedForMetadata: Set<String> = skippedAlways.union(["attachment", "file-history-snapshot", "file-history-delta"])
    static let known: Set<String> = skippedForMetadata.union([
        "user", "assistant", "system", "attachment", "last-prompt", "session-owner", "custom-title", "ai-title",
        "agent-name", "queue-operation", "mode", "permission-mode", "pr-link", "cost-state", "tools-used",
        "relocated", "atis-latch", "isolation-latch", "frame-link",
    ])

    static func isKnown(_ type: String) -> Bool {
        known.contains(type) || type.hasPrefix("artifact-")
    }
}

extension KeyedDecodingContainer {
    /// Decodes a field if present and of the right type; anything else is nil, never an error.
    func lenient<T: Decodable>(_ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }
}

struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Shared by both decode levels. Only requested keys are materialized, so unknown or heavy fields cost little.
struct RawEnvelope: Decodable {
    var type: String?
    var subtype: String?
    var uuid: String?
    var parentUuid: String?
    var logicalParentUuid: String?
    var timestamp: String?
    var sessionId: String?
    var cwd: String?
    var gitBranch: String?
    var entrypoint: String?
    var version: String?
    var isSidechain: Bool?
    var isMeta: Bool?
    var isCompactSummary: Bool?
    var promptSource: String?
    /// `permissionMode` of a `user` or `permission-mode` line; `effort` of an `assistant` line (cli-facts).
    var permissionMode: String?
    var effort: String?
    /// `thinkingDisplay` of an `assistant` line. Under `updates`, a thinking block with text is narration
    /// (cli-facts.md, "Narration"): shown as the agent's text.
    var thinkingDisplay: String?
    /// `origin.kind` of a user line: `human`, or a CLI event (`task-notification`, `peer`, `plugin`, …).
    var originKind: String?
    var customTitle: String?
    var aiTitle: String?
    var agentName: String?
    var lastPrompt: String?
    var relocatedCwd: String?
    /// A `pr-link` line's pull request.
    var pullRequest: PullRequestRef?
    var message: RawMessage?
    var systemContent: String?
    var compactMetadata: RawCompact?
    var attachmentKind: String?
    /// A message the user sent while a turn ran, read as the `user` line it would have been.
    var isQueuedPrompt = false
    /// `toolUseResult.answers` of a user line (AskUserQuestion), full decode only.
    var answers: [String: String]?

    /// Set by the decoder's userInfo: decode content blocks (full) or only prompt text (metadata).
    static let fullKey = CodingUserInfoKey(rawValue: "full")!

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        let full = decoder.userInfo[Self.fullKey] as? Bool ?? false
        type = c.lenient(AnyKey("type"))
        subtype = c.lenient(AnyKey("subtype"))
        uuid = c.lenient(AnyKey("uuid"))
        parentUuid = c.lenient(AnyKey("parentUuid"))
        logicalParentUuid = c.lenient(AnyKey("logicalParentUuid"))
        timestamp = c.lenient(AnyKey("timestamp"))
        sessionId = c.lenient(AnyKey("sessionId"))
        cwd = c.lenient(AnyKey("cwd"))
        gitBranch = c.lenient(AnyKey("gitBranch"))
        entrypoint = c.lenient(AnyKey("entrypoint"))
        version = c.lenient(AnyKey("version"))
        isSidechain = c.lenient(AnyKey("isSidechain"))
        isMeta = c.lenient(AnyKey("isMeta"))
        isCompactSummary = c.lenient(AnyKey("isCompactSummary"))
        promptSource = c.lenient(AnyKey("promptSource"))
        if type == "user" || type == "permission-mode" { permissionMode = c.lenient(AnyKey("permissionMode")) }
        if type == "assistant" {
            effort = c.lenient(AnyKey("effort"))
            thinkingDisplay = c.lenient(AnyKey("thinkingDisplay"))
        }
        switch type {
        case "custom-title": customTitle = c.lenient(AnyKey("customTitle"))
        case "ai-title": aiTitle = c.lenient(AnyKey("aiTitle"))
        case "agent-name": agentName = c.lenient(AnyKey("agentName"))
        case "last-prompt": lastPrompt = c.lenient(AnyKey("lastPrompt"))
        case "relocated": relocatedCwd = c.lenient(AnyKey("relocatedCwd"))
        case "pr-link":
            if let url: String = c.lenient(AnyKey("prUrl")) {
                let number: Int? = c.lenient(AnyKey("prNumber"))
                let repository: String? = c.lenient(AnyKey("prRepository"))
                if let number, let repository { pullRequest = PullRequestRef(repository: repository, number: number, url: url) }
                else { pullRequest = PullRequests.ref(url) }
            }
        case "system":
            systemContent = c.lenient(AnyKey("content"))
            compactMetadata = c.lenient(AnyKey("compactMetadata"))
        case "attachment":
            guard let a = try? c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("attachment")) else { break }
            attachmentKind = a.lenient(AnyKey("type"))
            // The CLI also queues task notifications (`commandMode`) and other agents' messages (`isMeta`) this way.
            let mode: String? = a.lenient(AnyKey("commandMode")), meta: Bool? = a.lenient(AnyKey("isMeta"))
            if attachmentKind == "queued_command", mode == "prompt", meta != true {
                type = "user"
                isQueuedPrompt = true
                message = RawMessage(a, full: full, promptText: true, contentKey: "prompt")
                if let o = try? a.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("origin")) { originKind = o.lenient(AnyKey("kind")) }
            }
        case "user", "assistant":
            if let m = try? c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("message")) {
                message = RawMessage(m, full: full, promptText: type == "user")
            }
            if type == "user", let o = try? c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("origin")) {
                originKind = o.lenient(AnyKey("kind"))
            }
            if full, type == "user", let r = try? c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("toolUseResult")) {
                answers = r.lenient(AnyKey("answers"))
            }
        default: break
        }
    }
}

extension RawEnvelope {
    /// The line's thinking blocks with text are narration, not thinking (cli-facts.md, "Narration").
    var narrates: Bool { type == "assistant" && thinkingDisplay == "updates" }
}

struct RawMessage {
    var id: String?
    var model: String?
    var usage: Usage?
    var text: String?            // string content
    var blocks: [RawBlock]?      // block content
    var heads: [BlockHead]?      // block kinds only (metadata level)
    /// The CLI's own "No response requested." reply (cli-facts, "Forks"): the model wrote nothing.
    var isFiller = false
    private static let filler = "No response requested."

    init(_ c: KeyedDecodingContainer<AnyKey>, full: Bool, promptText: Bool, contentKey: String = "content") {
        id = c.lenient(AnyKey("id"))
        model = c.lenient(AnyKey("model"))
        if let u: RawUsage = c.lenient(AnyKey("usage")) { usage = u.usage }
        guard full else {
            // Metadata level: a user prompt's text (string or text blocks), but never tool-result payloads,
            // which can be whole files.
            if promptText, let s: String = c.lenient(AnyKey(contentKey)) {
                text = s
                return
            }
            let raw: [RawBlockHead]? = c.lenient(AnyKey(contentKey))
            heads = raw?.map(\.head)
            isFiller = model == "<synthetic>" && raw?.map(\.text) == [Self.filler]
            if promptText, let raw, !raw.contains(where: { $0.head.type == "tool_result" }) {
                let texts = raw.compactMap(\.text)
                if !texts.isEmpty { text = texts.joined(separator: "\n") }
            }
            return
        }
        if let s: String = c.lenient(AnyKey(contentKey)) { text = s }
        else { blocks = c.lenient(AnyKey(contentKey)) }
        isFiller = model == "<synthetic>" && blocks?.map(\.text) == [Self.filler]
    }
}

struct RawUsage: Decodable {
    var usage: Usage
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        let cc = try? c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("cache_creation"))
        usage = Usage(
            inputTokens: c.lenient(AnyKey("input_tokens")) ?? 0,
            outputTokens: c.lenient(AnyKey("output_tokens")) ?? 0,
            cacheReadInputTokens: c.lenient(AnyKey("cache_read_input_tokens")) ?? 0,
            cacheCreationInputTokens: c.lenient(AnyKey("cache_creation_input_tokens")) ?? 0,
            cacheCreation5mTokens: cc?.lenient(AnyKey("ephemeral_5m_input_tokens")) ?? 0,
            cacheCreation1hTokens: cc?.lenient(AnyKey("ephemeral_1h_input_tokens")) ?? 0)
    }
}

struct RawBlock: Decodable {
    var type: String?
    var text: String?
    var thinking: String?
    var id: String?
    var name: String?
    var input: JSONValue?
    var toolUseID: String?
    var resultText: String?
    var resultImageCount = 0
    var isError: Bool?

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        type = c.lenient(AnyKey("type"))
        switch type {
        case "text": text = c.lenient(AnyKey("text"))
        case "thinking": thinking = c.lenient(AnyKey("thinking"))
        case "tool_use":
            id = c.lenient(AnyKey("id"))
            name = c.lenient(AnyKey("name"))
            input = c.lenient(AnyKey("input"))
        case "tool_result":
            toolUseID = c.lenient(AnyKey("tool_use_id"))
            isError = c.lenient(AnyKey("is_error"))
            if let s: String = c.lenient(AnyKey("content")) { resultText = s }
            else if let inner: [RawBlock] = c.lenient(AnyKey("content")) {
                resultText = inner.compactMap(\.text).joined(separator: "\n")
                resultImageCount = inner.count { $0.type == "image" }
            }
        default: break
        }
    }
}

/// The kind of a content block without its payload (text, thinking, tool input).
struct RawBlockHead: Decodable {
    var head: BlockHead
    /// Text of a `text` block (user prompts made of blocks).
    var text: String?
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        let type: String? = c.lenient(AnyKey("type"))
        if type == "text" { text = c.lenient(AnyKey("text")) }
        let thinking: String? = type == "thinking" ? c.lenient(AnyKey("thinking")) : nil
        head = BlockHead(
            type: type ?? "",
            toolName: type == "tool_use" ? c.lenient(AnyKey("name")) : nil,
            toolUseID: type == "tool_use" ? c.lenient(AnyKey("id")) : (type == "tool_result" ? c.lenient(AnyKey("tool_use_id")) : nil),
            isError: type == "tool_result" ? (c.lenient(AnyKey("is_error")) ?? false) : false,
            isEmptyThinking: type == "thinking" && (thinking ?? "").isEmpty,
            text: text ?? thinking)
        if type == "tool_use", NextSteps.isNextStepTool(head.toolName), let input: JSONValue = c.lenient(AnyKey("input")) {
            head.nextStep = NextSteps.head(input: input)
        }
    }
}

struct RawCompact: Decodable {
    var trigger: String?
    var preTokens: Int?
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        trigger = c.lenient(AnyKey("trigger"))
        preTokens = c.lenient(AnyKey("preTokens"))
    }
}

/// Turns line bytes into metadata or entries. Never throws: what it can't read becomes unsupported.
struct EntryDecoder {
    private let metadataDecoder = JSONDecoder()
    private let fullDecoder: JSONDecoder = {
        let d = JSONDecoder()
        d.userInfo[RawEnvelope.fullKey] = true
        return d
    }()

    static func parseDate(_ s: String?) -> Date? {
        guard let s else { return nil }
        return (try? Date(s, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)))
            ?? (try? Date(s, strategy: .iso8601))
    }

    enum Outcome<T> { case decoded(T), unsupported(UnsupportedLine) }

    func metadata(_ line: Line) -> Outcome<EntryMetadata> {
        guard let bytes = line.bytes, let raw = try? metadataDecoder.decode(RawEnvelope.self, from: bytes),
              let type = raw.type, KnownEntryType.isKnown(type)
        else { return .unsupported(UnsupportedLine(offset: line.offset, length: line.length, type: line.type)) }
        return .decoded(Self.makeMetadata(raw, type: type, line: line))
    }

    func entry(_ line: Line) -> TranscriptEntry {
        guard let bytes = line.bytes, let raw = try? fullDecoder.decode(RawEnvelope.self, from: bytes),
              let type = raw.type, KnownEntryType.isKnown(type)
        else { return .unsupported(UnsupportedLine(offset: line.offset, length: line.length, type: line.type)) }
        let m = Self.makeMetadata(raw, type: type, line: line)
        switch type {
        case "user":
            if let blocks = raw.message?.blocks, blocks.contains(where: { $0.type == "tool_result" }) {
                return .toolResults(m, blocks.filter { $0.type == "tool_result" }.map {
                    ToolResult(toolUseID: $0.toolUseID ?? "", text: $0.resultText ?? "", isError: $0.isError ?? false, answers: raw.answers,
                               imageCount: $0.resultImageCount)
                })
            }
            if let text = m.promptText { return .userPrompt(m, text: text) }
            return .event(m)
        case "assistant":
            let narrates = raw.narrates
            let blocks = (raw.message?.blocks ?? []).map { b -> ContentBlock in
                switch b.type {
                case "text": .text(b.text ?? "")
                case "thinking" where narrates && !(b.thinking ?? "").isEmpty: .text(b.thinking ?? "")
                case "thinking": .thinking(b.thinking ?? "")
                case "tool_use": .toolUse(id: b.id ?? "", name: b.name ?? "", input: b.input ?? .null)
                default: .unsupported(type: b.type)
                }
            }
            return .assistant(m, blocks)
        case "system":
            let compact = raw.compactMetadata.map {
                CompactInfo(trigger: $0.trigger, preTokens: $0.preTokens, logicalParentUuid: raw.logicalParentUuid)
            }
            return .system(m, SystemEvent(subtype: raw.subtype, content: raw.systemContent, compact: compact))
        case "attachment":
            return .attachment(m, kind: raw.attachmentKind)
        default:
            if let title = m.title { return .title(m, title) }
            return .event(m)
        }
    }

    private static func makeMetadata(_ raw: RawEnvelope, type: String, line: Line) -> EntryMetadata {
        var title: SessionTitle?
        if let t = raw.customTitle { title = SessionTitle(source: .custom, text: t) }
        else if let t = raw.aiTitle { title = SessionTitle(source: .ai, text: t) }
        else if let t = raw.agentName { title = SessionTitle(source: .agentName, text: t) }

        var promptText: String?
        var isToolResult = false
        var heads = raw.message?.heads ?? []
        if heads.isEmpty, let blocks = raw.message?.blocks {
            heads = blocks.map {
                BlockHead(type: $0.type ?? "", toolName: $0.name, toolUseID: $0.type == "tool_use" ? $0.id : $0.toolUseID,
                          isError: $0.isError ?? false,
                          isEmptyThinking: $0.type == "thinking" && ($0.thinking ?? "").isEmpty,
                          text: $0.text ?? $0.thinking,
                          nextStep: $0.type == "tool_use" && NextSteps.isNextStepTool($0.name) ? $0.input.map(NextSteps.head(input:)) : nil)
            }
        }
        if raw.narrates {
            for i in heads.indices where heads[i].type == "thinking" && !heads[i].isEmptyThinking {
                heads[i].type = "text"
            }
        }
        for i in heads.indices where heads[i].type != "text" { heads[i].text = nil }  // thinking that isn't shown as a reply
        var opensSideChat = false
        if type == "user", let msg = raw.message {
            isToolResult = heads.contains { $0.type == "tool_result" }
            if let s = msg.text {
                promptText = PromptText.clean(s)
                opensSideChat = SideChatMarker.opens(s)
            } else if let blocks = msg.blocks {
                isToolResult = blocks.contains { $0.type == "tool_result" }
                let texts = blocks.compactMap(\.text)
                if !isToolResult, !texts.isEmpty {
                    promptText = PromptText.clean(texts.joined(separator: "\n"))
                    opensSideChat = texts.contains(where: SideChatMarker.opens)
                }
            }
            // A prompt of images only (or images and nothing but reminders) is still a prompt, with no text.
            if promptText == nil, !isToolResult, heads.contains(where: { $0.type == "image" }) { promptText = "" }
        }
        return EntryMetadata(
            offset: line.offset, length: line.length, type: type, subtype: raw.subtype, uuid: raw.uuid,
            parentUuid: raw.parentUuid, timestamp: parseDate(raw.timestamp), sessionID: raw.sessionId,
            cwd: raw.cwd, gitBranch: raw.gitBranch, entrypoint: raw.entrypoint, version: raw.version,
            isSidechain: raw.isSidechain ?? false, isMeta: raw.isMeta ?? false,
            isCompactSummary: raw.isCompactSummary ?? false,
            messageID: type == "assistant" ? raw.message?.id : nil, model: raw.message?.model,
            usage: raw.message?.usage, title: title, promptText: promptText, isToolResult: isToolResult,
            promptSource: raw.promptSource, lastPrompt: raw.lastPrompt, relocatedCwd: raw.relocatedCwd,
            blocks: heads, originKind: raw.originKind, opensSideChat: opensSideChat,
            permissionMode: raw.permissionMode, effort: raw.effort, pullRequest: raw.pullRequest,
            isQueuedPrompt: raw.isQueuedPrompt, isFiller: raw.message?.isFiller ?? false,
            tokensBeforeCompaction: raw.compactMetadata?.preTokens)
    }
}

/// How a side chat's first message is recognised: a system reminder saying the Session was forked to ask
/// something on the side. The desktop app writes it (cli-facts, "Side questions"), and so does this app
/// (`SideChatMarker.reminder`), so both kinds are found the same way (ADR 0074).
public enum SideChatMarker {
    static let phrase = "to ask something on the side"

    static func opens(_ text: String) -> Bool {
        guard let start = text.range(of: SystemReminders.open),
              let end = text.range(of: SystemReminders.close, range: start.upperBound..<text.endIndex) else { return false }
        return text[start.upperBound..<end.lowerBound].contains(phrase)
    }

    /// The reminder this app puts in front of a side chat's first message.
    public static let reminder = """
        <system-reminder>
        The user forked this session at this point \(phrase): answer what they ask here. This is a side chat; \
        nothing in it goes back to the original session automatically. The working folder is shared with that \
        session, which may be editing too: don't commit, stash, reset or switch branches unless the user asks.
        </system-reminder>


        """

    /// The offset of a side chat's first message in its own file (rows before it were copied from the original).
    public static func openingOffset(in url: URL) -> ByteOffset? {
        (try? TranscriptFileReader(fileURL: url).readMetadata())?.items.first(where: \.opensSideChat)?.offset
    }

    /// Where lines with these uuids sit in a file (a side chat's branch points in its original). A Codex side chat's is a place
    /// in a file (`CodexRollout.Base.place`), as its lines don't name the one before.
    public static func offsets(of uuids: Set<String>, in url: URL) -> [String: ByteOffset] {
        if TranscriptFormat.of(url) == .codex {
            return uuids.reduce(into: [:]) { $0[$1] = CodexRollout.Base(place: $1).flatMap { CodexRollout.offset(of: $0, in: url) } }
        }
        guard !uuids.isEmpty, let items = try? TranscriptFileReader(fileURL: url).readMetadata().items else { return [:] }
        var out: [String: ByteOffset] = [:]
        for m in items { if let u = m.uuid, uuids.contains(u) { out[u] = m.offset } }
        return out
    }

    /// The text to show for a prompt the app sent to a side chat: without the reminder.
    public static func display(_ prompt: String) -> String {
        prompt.hasPrefix(reminder) ? String(prompt.dropFirst(reminder.count)) : prompt
    }

    /// The title a side chat gets: "btw: " and its first question, like the desktop app.
    public static func title(for question: String) -> String {
        let line = question.split(whereSeparator: \.isNewline).first.map(String.init) ?? question
        let short = line.count > 80 ? String(line.prefix(79)) + "…" : line
        return "btw: " + short.trimmingCharacters(in: .whitespaces)
    }
}

/// The user's text of a prompt line: system reminders dropped, pasted-content tags unwrapped. Nil when nothing
/// is left.
enum PromptText {
    static func clean(_ text: String) -> String? {
        SystemReminders.strip(PastedContent.unwrap(text)).map(SlashCommandText.clean)
    }
}

/// `<pasted_content id="…">…</pasted_content id="…">` tags the desktop app wraps around text the user pasted
/// (cli-facts.md). The desktop app shows the text without them; so do we. Only the tags go, the text stays.
enum PastedContent {
    nonisolated(unsafe) static let open = /<pasted_content(?: id="[^"]*")?>\n?/
    nonisolated(unsafe) static let close = /\n?<\/pasted_content(?: id="[^"]*")?>/

    static func unwrap(_ text: String) -> String {
        guard text.contains("pasted_content") else { return text }
        return text.replacing(open, with: "").replacing(close, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// `<system-reminder>…</system-reminder>` spans that a client puts into the user's message (the desktop app adds
/// "Linked sessions now…" as a text block before the prompt; cli-facts.md). They're for the model, not the
/// user: left out of the prompt's text everywhere (transcript, titles, search). A line that is only
/// reminders is not a prompt.
enum SystemReminders {
    static let open = "<system-reminder>"
    static let close = "</system-reminder>"

    static func strip(_ text: String) -> String? {
        guard text.contains(open) else { return text }
        var out = ""
        var rest = text[...]
        while let start = rest.range(of: open) {
            out += rest[..<start.lowerBound]
            guard let end = rest.range(of: close, range: start.upperBound..<rest.endIndex) else {
                rest = rest[start.lowerBound...]  // unclosed: keep it as written
                break
            }
            rest = rest[end.upperBound...]
        }
        out += rest
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
