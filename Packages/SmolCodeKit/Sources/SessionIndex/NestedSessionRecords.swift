import AppCore
import Foundation
import GRDB

/// A Session Claude started, offered or suggested from another one (nested Session, ADR 0205). The app's own data: the
/// JSONL of a child doesn't say who started it.
public struct NestedSessionRecord: Codable, Sendable, Equatable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "nested_session"

    public enum Kind: String, Codable, Sendable {
        /// The user asked for it: started at once.
        case asked
        /// "Start this in its own session?": Claude's call waits for the answer.
        case offer
        /// Claude's own idea: a card that waits as long as the user likes.
        case suggestion
        /// The task Claude was in the middle of, moved out so it can answer the user (ADR 0211): started at once.
        case handOff
    }

    public enum State: String, Codable, Sendable {
        /// The card waits for the user.
        case open
        /// An offer answered with New session: Claude writes the brief now.
        case accepted
        /// Every process slot is busy: starts when one is free.
        case waiting
        case started
        /// The user chose Do it here.
        case here
        case dismissed
        /// Claude took its suggestion back.
        case withdrawn
        /// Nobody answered: a suggestion's week is over, or an offer's turn ended.
        case expired
    }

    /// The `task_id` / `proposal_id` Claude knows it by.
    public var id: String
    public var parentId: String
    public var childId: String?
    /// The `tool_use` that shows the card, and the later one that started it, if another did.
    public var toolUseId: String?
    public var startToolUseId: String?
    public var kind: Kind
    public var state: State
    public var title: String
    /// Short handle ("cli-cleanup").
    public var name: String
    public var prompt: String?
    public var background: String?
    public var worktree: Bool
    /// It starts with a copy of the parent's conversation, not with `background` (ADR 0211).
    public var fork = false
    /// Chosen for the child; nil: the parent's.
    public var model: String?
    public var effort: String?
    public var mode: String?
    /// Why the last try to start it failed; the card says so.
    public var problem: String?
    public var createdAt: Date

    public init(id: String, parentId: String, toolUseId: String?, kind: Kind, state: State = .open, title: String, name: String,
                prompt: String? = nil, background: String? = nil, worktree: Bool = false, model: String? = nil,
                effort: String? = nil, mode: String? = nil, createdAt: Date) {
        self.id = id
        self.parentId = parentId
        self.toolUseId = toolUseId
        self.kind = kind
        self.state = state
        self.title = title
        self.name = name
        self.prompt = prompt
        self.background = background
        self.worktree = worktree
        self.model = model
        self.effort = effort
        self.mode = mode
        self.createdAt = createdAt
    }

    public var parent: SessionID { SessionID(parentId) }
    public var child: SessionID? { childId.map(SessionID.init) }
}

/// Something a parent's Claude hasn't been told yet: a child's report, or what the user did with a card. `wakes`: worth
/// a turn of its own; the others go with the user's next message.
public struct NestedNoteRecord: Codable, Sendable, Equatable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "nested_note"
    public var id: Int64?
    public var parentId: String
    /// The child's title.
    public var title: String
    public var text: String
    public var wakes: Bool

    public init(parentId: String, title: String, text: String, wakes: Bool) {
        self.parentId = parentId
        self.title = title
        self.text = text
        self.wakes = wakes
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

extension SessionIndexStore {
    public func nestedSessions() throws -> [NestedSessionRecord] {
        try db.read { try NestedSessionRecord.order(Column("createdAt"), Column("id")).fetchAll($0) }
    }

    public func save(_ record: NestedSessionRecord) throws { try db.write { try record.upsert($0) } }

    public func nestedNotes() throws -> [NestedNoteRecord] {
        try db.read { try NestedNoteRecord.order(Column("id")).fetchAll($0) }
    }

    public func add(_ note: NestedNoteRecord) throws -> NestedNoteRecord {
        try db.write { db in
            var note = note
            try note.insert(db)
            return note
        }
    }

    public func removeNestedNotes(_ ids: [Int64]) throws {
        _ = try db.write { try NestedNoteRecord.deleteAll($0, keys: ids) }
    }
}
