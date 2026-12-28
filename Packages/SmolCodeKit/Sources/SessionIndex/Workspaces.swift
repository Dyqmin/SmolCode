import AppCore
import Foundation
import GRDB

// Workspace › Section › Session (workspaces.md, ADR 0019). These tables are the only user data the app owns.

public struct WorkspaceRecord: Codable, Sendable, Equatable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "workspace"
    public var id: Int64?
    public var name: String
    public var sortOrder: Int
    /// The id of the Workspace's `MembershipRule` (ADR 0128).
    public var membership: String = MembershipRule.chosen.id

    public var membershipRule: MembershipRule { MembershipRule.named(membership) }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

public struct WorkspaceRepoRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "workspace_repo"
    public var workspaceId: Int64
    /// Absolute, normalized (`PathNormalizer`).
    public var path: String
}

public struct SectionRecord: Codable, Sendable, Equatable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "section"
    public enum Kind: String, Codable, Sendable { case repo, custom }
    public var id: Int64?
    public var workspaceId: Int64
    public var name: String
    public var kind: Kind
    public var repoPath: String?
    public var sortOrder: Int
    /// The folder new Sessions started from this Section's + preselect: the last one used there, else the
    /// repo (ADR 0047).
    public var defaultFolder: String? = nil

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

public struct SessionAssignmentRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "session_assignment"
    public var sessionId: String
    public var workspaceId: Int64
    public var sectionId: Int64
    /// Always true since ADR 0049 (every assignment is the user's or the app's choice); kept for old rows.
    public var manual: Bool
}

/// Path comparison for assignment: standardized, symlink-resolved, and `/private/tmp` ≡ `/tmp` even when
/// the path no longer exists (old Sessions often point at deleted folders).
public enum PathNormalizer {
    public static func normalize(_ path: String) -> String {
        var p = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        for alias in ["/private/tmp", "/private/var", "/private/etc"] where p == alias || p.hasPrefix(alias + "/") {
            p = String(p.dropFirst("/private".count))
        }
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// True when `ancestor` equals `path` or is a parent folder of it (component-wise, so `/a/b` isn't an
    /// ancestor of `/a/bc`).
    public static func isSameOrAncestor(_ ancestor: String, of path: String) -> Bool {
        path == ancestor || path.hasPrefix(ancestor == "/" ? "/" : ancestor + "/")
    }
}

extension SessionIndexStore {
    static func registerWorkspaceMigrations(_ m: inout DatabaseMigrator) {
        m.registerMigration("v2-workspaces") { db in
            try db.create(table: "workspace") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("sortOrder", .integer).notNull().defaults(to: 0)
            }
            try db.create(table: "workspace_repo") { t in
                t.column("workspaceId", .integer).notNull().references("workspace", onDelete: .cascade)
                t.column("path", .text).notNull()
                t.primaryKey(["workspaceId", "path"])
            }
            try db.create(table: "section") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("workspaceId", .integer).notNull().indexed().references("workspace", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("repoPath", .text)
                t.column("sortOrder", .integer).notNull().defaults(to: 0)
            }
            // No foreign key to `session`: the index is derived and may be rebuilt, but assignments are user
            // data and must survive that. Rows for vanished Sessions are harmless.
            try db.create(table: "session_assignment") { t in
                t.primaryKey("sessionId", .text)
                t.column("workspaceId", .integer).notNull().indexed().references("workspace", onDelete: .cascade)
                t.column("sectionId", .integer).notNull().references("section", onDelete: .cascade)
                t.column("manual", .boolean).notNull().defaults(to: false)
            }
        }
    }

    // MARK: Workspace editing

    @discardableResult
    public func createWorkspace(name: String, repos: [String] = []) throws -> WorkspaceRecord {
        let ws = try db.write { db -> WorkspaceRecord in
            let order = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sortOrder) + 1, 0) FROM workspace") ?? 0
            var ws = WorkspaceRecord(id: nil, name: name, sortOrder: order)
            try ws.insert(db)
            return ws
        }
        for repo in repos { try addRepo(repo, to: ws.id!) }
        return ws
    }

    public func renameWorkspace(_ id: Int64, to name: String) throws {
        try db.write { try $0.execute(sql: "UPDATE workspace SET name = ? WHERE id = ?", arguments: [name, id]) }
    }

    public func deleteWorkspace(_ id: Int64) throws {
        _ = try db.write { try WorkspaceRecord.deleteOne($0, key: id) }
    }

    /// Adds a repo folder and its Section. No Sessions come with it (ADR 0049): they're started here or imported.
    public func addRepo(_ path: String, to workspaceId: Int64) throws {
        let normalized = PathNormalizer.normalize(path)
        try db.write { db in
            guard try WorkspaceRepoRecord.filter(Column("workspaceId") == workspaceId && Column("path") == normalized).fetchCount(db) == 0
            else { return }
            try WorkspaceRepoRecord(workspaceId: workspaceId, path: normalized).insert(db)
            let order = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sortOrder) + 1, 0) FROM section WHERE workspaceId = ?",
                                         arguments: [workspaceId]) ?? 0
            var section = SectionRecord(id: nil, workspaceId: workspaceId, name: URL(fileURLWithPath: normalized).lastPathComponent,
                                        kind: .repo, repoPath: normalized, sortOrder: order)
            try section.insert(db)
        }
    }

    public func removeRepo(_ path: String, from workspaceId: Int64) throws {
        let normalized = PathNormalizer.normalize(path)
        try db.write { db in
            try WorkspaceRepoRecord.filter(Column("workspaceId") == workspaceId && Column("path") == normalized).deleteAll(db)
            // Its Section goes too, and the Sessions in it leave the Workspace (the assignment cascades).
            try SectionRecord.filter(Column("workspaceId") == workspaceId && Column("kind") == "repo" && Column("repoPath") == normalized).deleteAll(db)
        }
    }

    // MARK: Custom Sections (M2 step 29)

    /// Adds a custom Section at the end of a Workspace. Sessions only get into it by a manual move.
    @discardableResult
    public func createSection(named name: String, in workspaceId: Int64) throws -> SectionRecord {
        try db.write { db in
            let order = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sortOrder) + 1, 0) FROM section WHERE workspaceId = ?",
                                         arguments: [workspaceId]) ?? 0
            var section = SectionRecord(id: nil, workspaceId: workspaceId, name: name, kind: .custom, repoPath: nil, sortOrder: order)
            try section.insert(db)
            return section
        }
    }

    /// Renames any Section (a repo Section keeps its repo; only the label changes).
    public func renameSection(_ id: Int64, to name: String) throws {
        try db.write { try $0.execute(sql: "UPDATE section SET name = ? WHERE id = ?", arguments: [name, id]) }
    }

    /// Names a Session in the app only (ADR 0187); nil or blank goes back to its own title.
    public func renameSession(_ id: SessionID, to name: String?) throws {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try db.write { db in
            if name.isEmpty {
                try db.execute(sql: "DELETE FROM session_name WHERE sessionId = ?", arguments: [id.rawValue])
            } else {
                try db.execute(sql: "INSERT OR REPLACE INTO session_name (sessionId, name) VALUES (?, ?)", arguments: [id.rawValue, name])
            }
        }
    }

    /// Moves a Section to another one's place in the same Workspace: after it when moving down, before it when moving up.
    public func moveSection(_ id: Int64, toPlaceOf target: Int64) throws {
        try db.write { db in
            guard let section = try SectionRecord.fetchOne(db, key: id) else { return }
            var ids = try Int64.fetchAll(db, sql: "SELECT id FROM section WHERE workspaceId = ? ORDER BY sortOrder, id",
                                         arguments: [section.workspaceId])
            guard let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target), from != to else { return }
            ids.remove(at: from)
            ids.insert(id, at: to)
            for (i, id) in ids.enumerated() {
                try db.execute(sql: "UPDATE section SET sortOrder = ? WHERE id = ?", arguments: [i, id])
            }
        }
    }

    /// Deletes a Section; its Sessions leave the Workspace (their transcripts stay, and Session search can
    /// import them again). A repo Section takes its folder out of the Workspace too (ADR 0049).
    public func deleteSection(_ id: Int64) throws {
        try db.write { db in
            guard let section = try SectionRecord.fetchOne(db, key: id) else { return }
            try SessionAssignmentRecord.filter(Column("sectionId") == id).deleteAll(db)
            if section.kind == .repo, let path = section.repoPath {
                try WorkspaceRepoRecord.filter(Column("workspaceId") == section.workspaceId && Column("path") == path).deleteAll(db)
            }
            try section.delete(db)
        }
    }

    /// Puts a Session into a Section (a new Session, an import, a drag): the only way into a Workspace.
    public func moveSession(_ id: SessionID, toSection sectionId: Int64) throws {
        try db.write { db in
            guard let section = try SectionRecord.fetchOne(db, key: sectionId) else { return }
            try SessionAssignmentRecord(sessionId: id.rawValue, workspaceId: section.workspaceId, sectionId: sectionId, manual: true).upsert(db)
            try db.execute(sql: "DELETE FROM session_exclusion WHERE sessionId = ?", arguments: [id.rawValue])
        }
    }

    /// Takes a Session out of a Workspace: it goes back to Unsorted until it's imported again. It's also
    /// excluded there, so the Workspace's rule doesn't add it back (ADR 0128).
    public func removeSession(_ id: SessionID, fromWorkspace workspaceId: Int64) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM session_assignment WHERE sessionId = ? AND workspaceId = ?",
                           arguments: [id.rawValue, workspaceId])
            try db.execute(sql: "INSERT OR IGNORE INTO session_exclusion (sessionId, workspaceId) VALUES (?, ?)",
                           arguments: [id.rawValue, workspaceId])
        }
    }

    /// The folder new Sessions from this Section's + start in (nil: No folder).
    public func setDefaultFolder(_ path: String?, ofSection sectionId: Int64) throws {
        try db.write { try $0.execute(sql: "UPDATE section SET defaultFolder = ? WHERE id = ?", arguments: [path, sectionId]) }
    }

    /// The custom Section named `name` in a Workspace, created at the end if missing ("No folder").
    public func customSection(named name: String, in workspaceId: Int64) throws -> SectionRecord {
        if let existing = try db.read({ try SectionRecord.filter(Column("workspaceId") == workspaceId && Column("kind") == "custom"
                                                                && Column("name") == name).fetchOne($0) }) {
            return existing
        }
        return try createSection(named: name, in: workspaceId)
    }

    // MARK: Reading

    public func workspaces() throws -> [WorkspaceRecord] {
        try db.read { try WorkspaceRecord.order(Column("sortOrder"), Column("id")).fetchAll($0) }
    }

    public func repos(of workspaceId: Int64) throws -> [String] {
        try db.read { try String.fetchAll($0, sql: "SELECT path FROM workspace_repo WHERE workspaceId = ? ORDER BY path", arguments: [workspaceId]) }
    }

    public func sections(of workspaceId: Int64) throws -> [SectionRecord] {
        try db.read { try SectionRecord.filter(Column("workspaceId") == workspaceId).order(Column("sortOrder"), Column("id")).fetchAll($0) }
    }

    /// Where a Session is: assigned, or added by its Workspace's rule (`manual` false, ADR 0128). Nil: Unsorted.
    public func assignment(of id: SessionID) throws -> SessionAssignmentRecord? {
        try db.read { db in
            try SessionAssignmentRecord.fetchOne(db, sql: Membership.with + """
                SELECT sessionId, workspaceId, sectionId, manual FROM membership WHERE sessionId = ?
                """, arguments: [id.rawValue])
        }
    }

    /// The most used cwds among Unsorted Sessions: suggestions when creating a Workspace.
    /// Folders of the most recently active Sessions, newest first (the composer's folder chip).
    public func recentFolders(limit: Int = 20, excluding prefix: String? = nil) throws -> [String] {
        try db.read { db in
            try String.fetchAll(db, sql: """
                SELECT cwd FROM session WHERE cwd IS NOT NULL AND isRun = 0 AND (? IS NULL OR cwd NOT LIKE ? || '%')
                GROUP BY cwd ORDER BY MAX(lastActivityAt) DESC LIMIT ?
                """, arguments: [prefix, prefix, limit])
        }
    }

    public func suggestedRepos(limit: Int = 12) throws -> [(path: String, sessions: Int)] {
        try db.read { db in
            try Row.fetchAll(db, sql: Membership.with + """
                SELECT cwd, COUNT(*) AS n FROM session
                WHERE cwd IS NOT NULL AND isRun = 0 AND id NOT IN (SELECT sessionId FROM membership)
                GROUP BY cwd ORDER BY n DESC LIMIT ?
                """, arguments: [limit]).map { (path: $0["cwd"], sessions: $0["n"]) }
        }
    }
}

/// The few columns a sidebar row needs. Long prompt text is cut in SQL so it never enters memory whole.
public struct SessionSummary: Codable, Sendable, Equatable, Identifiable, FetchableRecord {
    public var id: String
    public var title: String?
    public var firstPrompt: String?
    public var cwd: String?
    public var lastActivityAt: Date?
    public var entrypointsSeen: String?
    public var cacheTTL: String?
    public var lastResponseAt: Date?
    /// How much of the last call came from the prompt cache (`CacheWarmth.hitRatio`).
    public var cacheHitRatio: Double?
    /// The first user line's uuid: shared by a Session and its forks (ADR 0039).
    public var rootUuid: String?
    public var bornAt: Date?
    /// The transcript file and branch (Session search's preview and filter).
    public var path: String? = nil
    public var gitBranch: String? = nil
    /// The last turn's recap and whether it waits on the user (ADR 0144).
    public var nextStepRecap: String? = nil
    public var nextStepBlocked: Bool? = nil
    /// The name given in the app (ADR 0187).
    public var name: String? = nil
    /// Which agent runs it (ADR 0213).
    public var harness: Harness = .claudeCode

    public var sessionID: SessionID { SessionID(id) }
    public var displayName: String { name ?? originalName }
    /// Its name without one given in the app.
    public var originalName: String { title ?? firstPrompt ?? harness.unnamed(id) }

    /// `CacheWarmth.hitRatio` of the usage as `Usage` encodes it: read here once, not by each row each time it's drawn.
    static let cacheHitRatioSQL = """
        (SELECT u.read / NULLIF(u.read + u.input + u.written, 0) FROM (
            SELECT CAST(s.lastUsageJSON ->> 'cacheReadInputTokens' AS REAL) AS read, s.lastUsageJSON ->> 'inputTokens' AS input,
                   s.lastUsageJSON ->> 'cacheCreationInputTokens' AS written
            WHERE json_valid(s.lastUsageJSON)) u) AS cacheHitRatio
        """

    /// `lastActivityAt` to the minute, all that shows: nearly every line the CLI appends moves it, and the sidebar
    /// would change with each one. Order by `s.lastActivityAt`.
    static let selectSQL = """
        SELECT s.id, s.title, substr(s.firstPrompt, 1, 160) AS firstPrompt, s.cwd,
               strftime('%Y-%m-%d %H:%M', s.lastActivityAt) AS lastActivityAt,
               s.entrypointsSeen, s.cacheTTL, s.lastResponseAt, \(cacheHitRatioSQL), s.rootUuid, s.bornAt,
               s.path, s.gitBranch, s.nextStepRecap, s.nextStepBlocked, s.harness,
               (SELECT name FROM session_name WHERE sessionId = s.id) AS name
        FROM session s
        """
}

/// A side chat as its original's transcript and the Side chat panel show it (ADR 0074).
public struct SideChatSummary: Codable, Sendable, Equatable, Identifiable, FetchableRecord {
    public var id: String
    public var title: String?
    /// The original's line it branched after; nil when nothing was asked yet.
    public var sideChatBranchUuid: String?
    public var bornAt: Date?
    public var lastActivityAt: Date?
    public var cwd: String?

    public var sessionID: SessionID { SessionID(id) }
    /// The question, without the "btw: " the title starts with.
    public var question: String {
        guard let title else { return "Side chat" }
        return title.hasPrefix("btw: ") ? String(title.dropFirst(5)) : title
    }

    public init(id: String, title: String?, sideChatBranchUuid: String?, bornAt: Date?, lastActivityAt: Date? = nil, cwd: String? = nil) {
        self.id = id
        self.title = title
        self.sideChatBranchUuid = sideChatBranchUuid
        self.bornAt = bornAt
        self.lastActivityAt = lastActivityAt
        self.cwd = cwd
    }
}

/// A Session as Session search lists it: its summary and its assignment (nil: Unsorted).
public struct SearchableSession: Sendable, Equatable, Identifiable {
    public var summary: SessionSummary
    public var workspaceId: Int64?
    public var sectionId: Int64?
    public var id: String { summary.id }
    public init(summary: SessionSummary, workspaceId: Int64?, sectionId: Int64?) {
        self.summary = summary
        self.workspaceId = workspaceId
        self.sectionId = sectionId
    }
}

/// Everything the sidebar shows for one Workspace.
public struct SidebarSnapshot: Sendable, Equatable {
    public struct Section: Sendable, Equatable, Identifiable {
        public var record: SectionRecord
        public var sessions: [SessionSummary]
        public var id: Int64 { record.id ?? -1 }
    }
    public var workspaces: [WorkspaceRecord] = []
    /// Every harness's Accounts, each one's Default Account before its others (ADRs 0109, 0228).
    public var accounts: [AccountRecord] = []
    /// The Accounts new Sessions start under, by Workspace. None: the harness's Default Account.
    public var workspaceAccounts: [Int64: [Harness: Int64]] = [:]
    public var workspaceId: Int64?
    public var sections: [Section] = []
    public var unsortedCount = 0
    /// Session counts per Workspace (for the switcher).
    public var sessionCounts: [Int64: Int] = [:]
    /// Repo folders per Workspace: a Section each (ADR 0047).
    public var folderCounts: [Int64: Int] = [:]
    /// Sessions whose last turn stopped until the user answers (ADR 0144), in every Workspace. Not Unsorted ones:
    /// nothing in the sidebar or the Workspace menu would lead to them.
    public var blocked: Set<String> = []
    /// Names given in the app, by Session ID (ADR 0187).
    public var names: [String: String] = [:]

    public init() {}
}

extension SessionIndexStore {
    /// Builds the sidebar for one Workspace. Used inside a GRDB `ValueObservation`.
    public static func sidebar(_ db: Database, workspaceId: Int64?) throws -> SidebarSnapshot {
        var snap = SidebarSnapshot()
        snap.workspaces = try WorkspaceRecord.order(Column("sortOrder"), Column("id")).fetchAll(db)
        snap.accounts = try AccountRecord.order(Column("id")).fetchAll(db)
        snap.workspaceAccounts = try workspaceAccounts(db)
        let ws = workspaceId.flatMap { id in snap.workspaces.contains { $0.id == id } ? id : nil } ?? snap.workspaces.first?.id
        snap.workspaceId = ws
        snap.unsortedCount = try Int.fetchOne(db, sql: Membership.with + """
            SELECT COUNT(*) FROM session WHERE isRun = 0 AND isSideChat = 0 AND id NOT IN (SELECT sessionId FROM membership)
            """) ?? 0
        for row in try Row.fetchAll(db, sql: Membership.with + """
            SELECT a.workspaceId, COUNT(*) AS n FROM membership a JOIN session s ON s.id = a.sessionId
            WHERE s.isRun = 0 AND s.isSideChat = 0 GROUP BY a.workspaceId
            """) {
            snap.sessionCounts[row["workspaceId"]] = row["n"]
        }
        for row in try Row.fetchAll(db, sql: "SELECT workspaceId, COUNT(*) AS n FROM section WHERE kind = 'repo' GROUP BY workspaceId") {
            snap.folderCounts[row["workspaceId"]] = row["n"]
        }
        snap.blocked = Set(try String.fetchAll(db, sql: Membership.with + """
            SELECT id FROM session WHERE nextStepBlocked = 1 AND isRun = 0 AND isSideChat = 0
            AND id IN (SELECT sessionId FROM membership)
            """))
        for row in try Row.fetchAll(db, sql: "SELECT sessionId, name FROM session_name") { snap.names[row["sessionId"]] = row["name"] }
        guard let ws else { return snap }
        let sections = try SectionRecord.filter(Column("workspaceId") == ws).order(Column("sortOrder"), Column("id")).fetchAll(db)
        let rows = try Row.fetchAll(db, sql: Membership.with + """
            SELECT a.sectionId AS membershipSectionId, x.* FROM (
            """ + SessionSummary.selectSQL + """
             ) x JOIN membership a ON a.sessionId = x.id JOIN session s ON s.id = x.id
            WHERE a.workspaceId = ? AND s.isRun = 0 AND s.isSideChat = 0 ORDER BY s.lastActivityAt DESC, x.id
            """, arguments: [ws])
        var grouped: [Int64: [SessionSummary]] = [:]
        for row in rows { grouped[row["membershipSectionId"] ?? -1, default: []].append(try SessionSummary(row: row)) }
        snap.sections = sections.map { SidebarSnapshot.Section(record: $0, sessions: grouped[$0.id ?? -1] ?? []) }
        return snap
    }

    /// Unsorted Sessions, newest first. Fetched only while the Unsorted group is expanded.
    /// Every Session Session search can find (Automated runs excluded), most recent first, with where it's
    /// assigned (ADR 0046).
    public static func searchableSessions(_ db: Database, limit: Int = 20_000) throws -> [SearchableSession] {
        let rows = try Row.fetchAll(db, sql: Membership.with + """
            SELECT s.id, s.title, substr(s.firstPrompt, 1, 300) AS firstPrompt, s.cwd, s.lastActivityAt,
                   s.entrypointsSeen, s.cacheTTL, s.lastResponseAt, \(SessionSummary.cacheHitRatioSQL), s.rootUuid, s.bornAt,
                   s.path, s.gitBranch, s.harness, (SELECT name FROM session_name WHERE sessionId = s.id) AS name,
                   a.workspaceId AS assignedWorkspaceId, a.sectionId AS assignedSectionId
            FROM session s LEFT JOIN membership a ON a.sessionId = s.id
            WHERE s.isRun = 0 AND s.isSideChat = 0
            ORDER BY s.lastActivityAt DESC, s.id LIMIT ?
            """, arguments: [limit])
        return try rows.map {
            SearchableSession(summary: try SessionSummary(row: $0), workspaceId: $0["assignedWorkspaceId"],
                              sectionId: $0["assignedSectionId"])
        }
    }

    /// The side chats of a fork family (ADR 0074), oldest first: every side chat sharing `rootUuid`, including
    /// ones opened but never asked anything (no branch point; the panel leaves them out).
    public static func sideChats(_ db: Database, rootUuid: String) throws -> [SideChatSummary] {
        try SideChatSummary.fetchAll(db, sql: """
            SELECT id, title, sideChatBranchUuid, bornAt, lastActivityAt, cwd FROM session
            WHERE isSideChat = 1 AND rootUuid = ? ORDER BY bornAt, id
            """, arguments: [rootUuid])
    }

    /// Every Section of every Workspace (Session search labels rows with their Section).
    public static func allSections(_ db: Database) throws -> [SectionRecord] {
        try SectionRecord.order(Column("workspaceId"), Column("sortOrder")).fetchAll(db)
    }

    public static func unsorted(_ db: Database, limit: Int) throws -> [SessionSummary] {
        try SessionSummary.fetchAll(db, sql: Membership.with + SessionSummary.selectSQL + """
             WHERE s.isRun = 0 AND s.isSideChat = 0 AND s.id NOT IN (SELECT sessionId FROM membership)
             ORDER BY s.lastActivityAt DESC, s.id LIMIT ?
            """, arguments: [limit])
    }
}
