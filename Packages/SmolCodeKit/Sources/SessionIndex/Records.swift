import AppCore
import Foundation
import GRDB
import ReadModel

/// One row of the `session` table. Schema: read-model.md.
public struct SessionRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "session"

    public var id: String
    public var path: String
    public var cwd: String?
    public var encodedFolder: String
    public var title: String?
    public var titleSource: String?
    public var firstPrompt: String?
    public var lastPrompt: String?
    public var gitBranch: String?
    public var createdAt: Date?
    public var lastActivityAt: Date?
    public var size: Int64
    public var inode: Int64
    public var mtime: Date
    public var readOffset: Int64
    public var lastSeenOffset: Int64
    public var dirty: Bool
    /// The latest line's entrypoint (`cli` = terminal, `sdk-cli` = headless): billing evidence (ADR 0027).
    public var entrypoint: String?
    /// Every entrypoint seen, comma-separated and sorted.
    public var entrypointsSeen: String?
    public var model: String?
    public var lastUsageJSON: String?
    /// TTL of the most recent cache write (`5m` / `1h`), for the Cache ring.
    public var cacheTTL: String?
    public var lastCacheWriteAt: Date?
    /// When the last main-thread API response landed: a cache read refreshes the TTL too (Cache ring).
    public var lastResponseAt: Date?
    /// Set when a `relocated` entry changed the cwd (Workspace assignment re-runs).
    public var relocated: Bool
    /// An automated run: a Session whose cwd is inside a temp folder, typically `claude -p` started by
    /// another Session from its scratchpad (ADR 0038). Hidden: kept out of Sections, Unsorted and prompt history.
    public var isRun: Bool = false
    /// The Session that started this run, when the cwd names one (a Session ID as a path component).
    public var runParentId: String?
    /// The uuid of the file's first user line. Forks share their parent's (ADR 0039).
    public var rootUuid: String?
    /// When the transcript file was created: the oldest Session of a fork family is the original.
    public var bornAt: Date?
    /// A side chat: a fork made to ask something on the side (ADR 0074). Hidden from the sidebar and Session
    /// search; shown as a marker in its original's transcript and in the Side chat panel.
    public var isSideChat: Bool = false
    /// The parent's line the side chat branched after (`parentUuid` of its first message). Nil for a side chat
    /// that was opened but never asked anything.
    public var sideChatBranchUuid: String?
    /// The permission mode the latest `user` or `permission-mode` line records, and the effort the latest main
    /// reply ran at (ADR 0103). What the controls under the composer show while no process runs.
    public var permissionMode: String?
    public var effort: String?
    /// The last turn's next step (ADR 0144): its recap, and whether the agent stopped until the user answers.
    /// Cleared by the next prompt.
    public var nextStepRecap: String?
    public var nextStepBlocked: Bool = false
    /// The branches the Session's own lines were on (`gitBranch`), first seen first, one per line (ADR 0177): where
    /// to look for pull requests it didn't open itself.
    public var branches: String?
    /// How far the Session's pull requests and branches are read. Behind `readOffset` only for rows read before
    /// they were indexed, until the idle pass catches up (ADR 0177).
    public var prOffset: Int64 = 0

    /// Which agent runs it (ADR 0213), and that agent's own ID for the conversation when it isn't the Session's (Codex).
    public var harness: Harness = .claudeCode
    public var threadId: String?
    /// What fills the context and its window, when the transcript says both (Codex). Else they come from `lastUsageJSON`.
    public var contextTokens: Int?
    public var contextWindow: Int?

    public var sessionID: SessionID { SessionID(id) }
    public var branchList: [String] { (branches ?? "").split(separator: "\n").map(String.init) }
    public var url: URL { URL(fileURLWithPath: path) }

    /// The Session's own name: the latest title, else the first prompt. One given in the app wins over it
    /// (`SidebarSnapshot.names`, ADR 0187).
    public var displayName: String {
        title ?? firstPrompt.map { String($0.prefix(120)) } ?? harness.unnamed(id)
    }

    public var fileState: TranscriptFileState {
        TranscriptFileState(readOffset: ByteOffset(readOffset), lastSeenOffset: ByteOffset(lastSeenOffset),
                            inode: UInt64(inode), size: UInt64(size))
    }

    /// The row without what nearly every append moves (size, read offset, dirty, last activity): what the selected
    /// Session's views show (none of those) changes far less often.
    public var ignoringAppends: SessionRecord {
        var r = self
        (r.size, r.inode, r.mtime, r.readOffset, r.dirty, r.lastActivityAt) = (0, 0, .distantPast, 0, false, nil)
        r.prOffset = 0
        return r
    }
}

extension Harness: DatabaseValueConvertible {}

extension Harness {
    /// What a Session without a title or prompt is called. A Codex file is there a moment before its first prompt.
    func unnamed(_ id: String) -> String { self == .codex ? "New Session" : id }
}

/// A Session started here with a harness that names its conversations itself (Codex, ADR 0213): the app's ID and the harness's.
/// The app's own data, not rebuilt from the files.
public struct HarnessThreadRecord: Codable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "harness_thread"
    public var sessionId: String
    public var harness: Harness
    public var threadId: String
}

public struct PromptRecord: Codable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "prompt"
    public var sessionId: String
    public var uuid: String?
    public var timestamp: Date?
    public var cwd: String?
    public var text: String
}

public struct PromptHit: Codable, Sendable, Equatable, FetchableRecord {
    public var sessionId: String
    public var uuid: String?
    public var timestamp: Date?
    public var cwd: String?
    public var text: String
}

public struct UnsupportedEntryRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "unsupported_entry"
    public var sessionId: String
    public var offset: Int64
    public var type: String?
}

/// One of a Session's pull requests (ADR 0177): `link` from a `pr-link` line of its own (not one a fork copied
/// from its parent), `branch` found on GitHub by a branch the Session was on.
public struct SessionPullRequestRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "session_pr"
    public var sessionId: String
    public var url: String
    public var repository: String
    public var number: Int
    public var source: String
    public var seenAt: Date?

    public init(sessionId: String, url: String, repository: String, number: Int, source: String, seenAt: Date?) {
        self.sessionId = sessionId
        self.url = url
        self.repository = repository
        self.number = number
        self.source = source
        self.seenAt = seenAt
    }
}
