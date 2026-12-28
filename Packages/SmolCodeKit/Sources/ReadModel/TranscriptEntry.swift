import AppCore
import Foundation

/// Per-session file bookkeeping kept by the index.
public struct TranscriptFileState: Sendable, Equatable {
    public var readOffset: ByteOffset      // how far the index has read
    public var lastSeenOffset: ByteOffset  // where the user last looked (recorded; nothing shows it since ADR 0122)
    public var inode: UInt64               // a changed inode means the file was rewritten → rescan
    public var size: UInt64                // a size below readOffset means the file was rewritten → rescan

    public init(readOffset: ByteOffset, lastSeenOffset: ByteOffset, inode: UInt64, size: UInt64) {
        self.readOffset = readOffset
        self.lastSeenOffset = lastSeenOffset
        self.inode = inode
        self.size = size
    }
}

/// Where a Session's name came from. The latest title entry of any source wins (read-model.md).
public enum TitleSource: String, Sendable, Codable {
    case custom = "custom-title"
    case ai = "ai-title"
    case agentName = "agent-name"
}

public struct SessionTitle: Sendable, Equatable {
    public var source: TitleSource
    public var text: String
}

/// Token usage of one API message (`assistant.message.usage`).
public struct Usage: Sendable, Equatable, Codable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadInputTokens: Int
    public var cacheCreationInputTokens: Int
    public var cacheCreation5mTokens: Int
    public var cacheCreation1hTokens: Int

    /// The cache TTL of this message's cache write, if it wrote any (feeds the Cache ring).
    public var cacheWriteTTL: CacheTTL? {
        if cacheCreation1hTokens > 0 { return .oneHour }
        if cacheCreation5mTokens > 0 { return .fiveMinutes }
        return nil
    }
}

public enum CacheTTL: String, Sendable, Codable {
    case fiveMinutes = "5m"
    case oneHour = "1h"
}

/// Metadata decode of one line: the envelope plus the few fields the index needs.
/// Content blocks are not decoded at this level.
public struct EntryMetadata: Sendable, Equatable {
    public var offset: ByteOffset
    public var length: Int
    public var type: String
    public var subtype: String?
    public var uuid: String?
    public var parentUuid: String?
    public var timestamp: Date?
    public var sessionID: String?
    public var cwd: String?
    public var gitBranch: String?
    public var entrypoint: String?
    public var version: String?
    public var isSidechain: Bool
    public var isMeta: Bool
    public var isCompactSummary: Bool
    /// `message.id` of an assistant line. Display groups by this; identity uses `uuid`.
    public var messageID: String?
    public var model: String?
    public var usage: Usage?
    public var title: SessionTitle?
    /// Text of a `user` line whose content is a string or text blocks (not tool results). Empty for a prompt of
    /// images only.
    public var promptText: String?
    public var isToolResult: Bool
    public var promptSource: String?
    public var lastPrompt: String?
    public var relocatedCwd: String?
    /// Kinds of the line's content blocks (assistant blocks, user tool results), without their payload.
    public var blocks: [BlockHead] = []
    /// `origin.kind` of a user line (cli-facts, "user"). `nil` or `human` is the user; anything else is the CLI.
    public var originKind: String? = nil
    /// A user line whose system reminder says the Session was forked "to ask something on the side": the
    /// first message of a side chat (cli-facts, "Side questions"; ADR 0074). Its `parentUuid` is where it branched.
    public var opensSideChat: Bool = false
    /// The permission mode a `user` or `permission-mode` line records (ADR 0103).
    public var permissionMode: String? = nil
    /// The reasoning effort an `assistant` line ran at (ADR 0103).
    public var effort: String? = nil
    /// A `pr-link` line's pull request (ADR 0153), or the one a Codex command opened (ADR 0177).
    public var pullRequest: PullRequestRef? = nil
    /// The user sent it while a turn ran, and Claude got it in the middle of that turn (cli-facts, "Messages sent during a
    /// turn"). A prompt in every way, except that it never starts a new branch.
    public var isQueuedPrompt = false
    /// The CLI's "No response requested.", written when a Session goes on after a turn that was cut: no row.
    public var isFiller = false
    /// What fills the context after this line, for a harness whose file says it (Codex).
    public var contextFill: ContextFill? = nil
    /// A line about the Session's goal (Codex): it was set or goes on, or it started a turn (ADR 0226).
    public var goal: GoalLine?
    /// Tokens in context before the compaction this line marks, when the line has it itself.
    public var tokensBeforeCompaction: Int? = nil

    /// A prompt the user typed: a `user` entry that's not meta, not a tool result, not a compact summary,
    /// and not a message the CLI injected (a background task finishing, a subagent's hand-back, a plugin).
    public var isRealPrompt: Bool {
        type == "user" && !isMeta && !isToolResult && !isCompactSummary && promptText != nil
            && (originKind == nil || originKind == "human") && promptSource != "system" && !isInterruptMarker
            && !isCommandOutput && !isNestedSessionsNote
    }

    /// What a slash command run in the TUI printed (`<local-command-stdout>`): not a prompt, a quiet row under it.
    public var isCommandOutput: Bool {
        type == "user" && !isToolResult && promptText.map { SlashCommandText.output($0) != nil } == true
    }

    /// The CLI's `[Request interrupted by user]` line after the user stopped a turn: shown as "Stopped".
    public var isInterruptMarker: Bool {
        type == "user" && !isToolResult && promptText.map(Interruption.isMarker) == true
    }

    /// A user-role line the CLI injected (`origin.kind` other than `human`): shown inside the tool group it
    /// arrived in, never as the user's message.
    public var isCLIEvent: Bool {
        type == "user" && !isToolResult && !isCompactSummary && promptText != nil
            && ((originKind != nil && originKind != "human") || promptSource == "system" || isNestedSessionsNote)
    }

    /// A turn the app started with nested Sessions' reports (ADR 0205): has no `origin`, so its text says so.
    private var isNestedSessionsNote: Bool { promptText.map(NestedSessions.isNote) == true }

    public var endOffset: ByteOffset { offset + ByteOffset(length) }

    /// How many images a prompt line carries (`image` blocks; cli-facts, "Images in prompts"). Their bytes are
    /// read only when shown (`PromptImages.read`).
    public var imageCount: Int { type == "user" && !isToolResult ? blocks.count { $0.type == "image" } : 0 }

    /// The line's last next step call (ADR 0144), if it has one.
    public var nextStep: NextStepHead? { blocks.last { $0.nextStep != nil }?.nextStep }
}

/// A content block's kind, tool name and tool-use ID, without the payload. Enough to group and summarize.
public struct BlockHead: Sendable, Equatable {
    public var type: String
    public var toolName: String?
    public var toolUseID: String?
    /// What the tool does, when the transcript says so (Codex); nil: known from its name (`ToolKind.ofClaudeTool`).
    public var toolKind: ToolKind? = nil
    public var isError: Bool
    /// A `thinking` block without text: the CLI leaves it out by default (cli-facts.md, "Thinking has no text").
    public var isEmptyThinking = false
    /// A `text` block's text (narration too), for whoever estimates its row's height. Nobody else looks at it.
    public var text: String? = nil
    /// A next step call's recap and `blocked` (ADR 0144), read in the metadata pass for the Session index.
    public var nextStep: NextStepHead? = nil
}

/// One content block of an assistant message.
public enum ContentBlock: Sendable, Equatable {
    case text(String)
    case thinking(String)
    case toolUse(id: String, name: String, input: JSONValue)
    case unsupported(type: String?)
}

/// One `tool_result` block of a user line.
public struct ToolResult: Sendable, Equatable {
    public var toolUseID: String
    public var text: String
    public var isError: Bool
    /// AskUserQuestion's answers by question (the line's `toolUseResult.answers`; cli-facts, "Answered questions").
    public var answers: [String: String]? = nil
    /// `image` blocks in the result (a Read of an image, a screenshot; ADR 0170). Their bytes are read only when
    /// shown (`PromptImages.read(_:at:toolUseID:)`).
    public var imageCount = 0
}

/// A `system` line.
public struct SystemEvent: Sendable, Equatable {
    public var subtype: String?
    public var content: String?
    public var compact: CompactInfo?
}

/// `compactMetadata` of a `system/compact_boundary` line.
public struct CompactInfo: Sendable, Equatable {
    public var trigger: String?
    public var preTokens: Int?
    public var logicalParentUuid: String?
}

/// A line that couldn't be understood: an unknown `type`, a malformed line, or a line without a type.
/// The raw bytes stay in the file; the debug view reads them on demand (`TranscriptFileReader.rawLine(at:)`).
public struct UnsupportedLine: Sendable, Equatable {
    public var offset: ByteOffset
    public var length: Int
    public var type: String?
}

/// One fully decoded JSONL line. Decoding is lenient: anything unknown becomes `.unsupported`, never a
/// failure. Field facts: docs/architecture/cli-facts.md.
public enum TranscriptEntry: Sendable, Equatable {
    case userPrompt(EntryMetadata, text: String)
    case toolResults(EntryMetadata, [ToolResult])
    case assistant(EntryMetadata, [ContentBlock])
    case system(EntryMetadata, SystemEvent)
    case attachment(EntryMetadata, kind: String?)
    case title(EntryMetadata, SessionTitle)
    /// A known type with no row of its own (session-owner, mode, cost-state, pr-link, last-prompt, …).
    case event(EntryMetadata)
    case unsupported(UnsupportedLine)

    public var metadata: EntryMetadata? {
        switch self {
        case .userPrompt(let m, _), .toolResults(let m, _), .assistant(let m, _), .system(let m, _),
             .attachment(let m, _), .title(let m, _), .event(let m):
            m
        case .unsupported:
            nil
        }
    }

    public var offset: ByteOffset {
        switch self {
        case .unsupported(let u): u.offset
        default: metadata!.offset
        }
    }
}

/// The result of reading a range of a transcript.
public struct ReadResult<Item: Sendable>: Sendable {
    public var items: [Item]
    /// Offset just past the last complete line. A trailing partial line is not consumed.
    public var newOffset: ByteOffset
    /// Lines that couldn't be understood (for the `unsupported_entry` table and the debug view).
    public var unsupported: [UnsupportedLine]
    /// Lines skipped by type without decoding (`api-request*`, and attachments at the metadata level).
    public var skippedCount: Int
    /// Most bytes held for one line during the read. Bounded by the largest *decoded* line, never by a
    /// skipped one.
    public var peakLineBufferBytes: Int = 0
}

/// Reads one transcript from an offset. Implementations must never write to ~/.claude.
public protocol TranscriptReading: Sendable {
    /// Metadata decode, for indexing. Skips `api-request*` and attachment lines without decoding them.
    func readMetadata(from offset: ByteOffset, upTo end: ByteOffset?) throws -> ReadResult<EntryMetadata>
    /// Full decode, for rows being displayed. Skips `api-request*` lines without decoding them.
    func readEntries(from offset: ByteOffset, upTo end: ByteOffset?) throws -> ReadResult<TranscriptEntry>
}
