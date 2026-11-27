import AppCore
import Foundation
import GRDB

// Workspace › Section › Session (workspaces.md, ADR 0019). These tables are the only user data the app owns.

public struct WorkspaceRecord: Codable, Sendable, Equatable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "workspace"
    public var id: Int64?
    public var name: String
    public var sortOrder: Int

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
    /// A manual move is never overridden automatically.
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

/// The result of auto-assignment for one Session.
public enum AutoAssignment: Equatable, Sendable {
    case section(workspaceId: Int64, sectionId: Int64)
    case unsorted
}

/// Assignment rules (workspaces.md, "Auto-assignment"). Pure, so it's tested without a database.
public struct WorkspaceMatcher: Sendable {
    public struct Repo: Sendable, Equatable {
        public var workspaceId: Int64
        public var sectionId: Int64
        public var path: String
        public init(workspaceId: Int64, sectionId: Int64, path: String) {
            self.workspaceId = workspaceId
            self.sectionId = sectionId
            self.path = path
        }
    }

    public var repos: [Repo]
    public init(repos: [Repo]) { self.repos = repos }

    /// 1. Repo paths equal to the cwd or an ancestor of it; the longest wins.
    /// 2. Exactly one Workspace has that repo → its repo Section.
    /// 3. None, or several Workspaces share it → Unsorted. Never guess.
    public func assign(cwd: String?) -> AutoAssignment {
        guard let cwd else { return .unsorted }
        let normalized = PathNormalizer.normalize(cwd)
        let matches = repos.filter { PathNormalizer.isSameOrAncestor($0.path, of: normalized) }
        guard let longest = matches.map(\.path.count).max() else { return .unsorted }
        let best = matches.filter { $0.path.count == longest }
        guard Set(best.map(\.workspaceId)).count == 1, let pick = best.first else { return .unsorted }
        return .section(workspaceId: pick.workspaceId, sectionId: pick.sectionId)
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
        try reassignSessions()
    }

    /// Adds a repo folder and its default Section, then re-runs auto-assignment.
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
        try reassignSessions()
    }

    public func removeRepo(_ path: String, from workspaceId: Int64) throws {
        let normalized = PathNormalizer.normalize(path)
        try db.write { db in
            try WorkspaceRepoRecord.filter(Column("workspaceId") == workspaceId && Column("path") == normalized).deleteAll(db)
            try SectionRecord.filter(Column("workspaceId") == workspaceId && Column("kind") == "repo" && Column("repoPath") == normalized).deleteAll(db)
        }
        try reassignSessions()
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

    /// Deletes a custom Section. Its Sessions lose their manual assignment and are sorted automatically
    /// again. Repo Sections go away by removing the repo from the Workspace instead.
    public func deleteSection(_ id: Int64) throws {
        let ids = try db.write { db -> [String] in
            guard let section = try SectionRecord.fetchOne(db, key: id), section.kind == .custom else { return [] }
            let moved = try String.fetchAll(db, sql: "SELECT sessionId FROM session_assignment WHERE sectionId = ?", arguments: [id])
            try SessionAssignmentRecord.filter(Column("sectionId") == id).deleteAll(db)
            try section.delete(db)
            return moved
        }
        if !ids.isEmpty { try reassignSessions(ids: ids) }
    }

    /// A manual move. It sticks: auto-assignment never overrides it.
    public func moveSession(_ id: SessionID, toSection sectionId: Int64) throws {
        try db.write { db in
            guard let section = try SectionRecord.fetchOne(db, key: sectionId) else { return }
            try SessionAssignmentRecord(sessionId: id.rawValue, workspaceId: section.workspaceId, sectionId: sectionId, manual: true).upsert(db)
            try db.execute(sql: "DELETE FROM session_removal WHERE sessionId = ? AND workspaceId = ?",
                           arguments: [id.rawValue, section.workspaceId])
        }
    }

    /// Takes a Session out of a Workspace for good: it goes back to Unsorted (or to another Workspace that has
    /// its repo), and auto-assignment never puts it back in this one. Moving it into a Section undoes it.
    public func removeSession(_ id: SessionID, fromWorkspace workspaceId: Int64) throws {
        try db.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO session_removal (sessionId, workspaceId) VALUES (?, ?)",
                           arguments: [id.rawValue, workspaceId])
            try db.execute(sql: "DELETE FROM session_assignment WHERE sessionId = ? AND workspaceId = ?",
                           arguments: [id.rawValue, workspaceId])
        }
        try reassignSessions(ids: [id.rawValue])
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

    /// Clears a manual move (and any removal from a Workspace) so auto-assignment applies again.
    public func resetAssignment(_ id: SessionID) throws {
        try db.write { db in
            _ = try SessionAssignmentRecord.deleteOne(db, key: id.rawValue)
            try db.execute(sql: "DELETE FROM session_removal WHERE sessionId = ?", arguments: [id.rawValue])
        }
        try reassignSessions(ids: [id.rawValue])
    }

    // MARK: Auto-assignment

    /// Re-runs auto-assignment for every Session without a manual assignment (or only `ids`). Writes only
    /// rows that change. Call after indexing (cwd or `relocated` changes) and after Workspace edits.
    @discardableResult
    public func reassignSessions(ids: [String]? = nil) throws -> Int {
        try db.write { db in
            let repos = try Row.fetchAll(db, sql: """
                SELECT r.workspaceId, r.path, s.id AS sectionId FROM workspace_repo r
                JOIN section s ON s.workspaceId = r.workspaceId AND s.kind = 'repo' AND s.repoPath = r.path
                """).map { WorkspaceMatcher.Repo(workspaceId: $0["workspaceId"], sectionId: $0["sectionId"], path: $0["path"]) }
            let matcher = WorkspaceMatcher(repos: repos)
            let existing = try SessionAssignmentRecord.fetchAll(db).reduce(into: [String: SessionAssignmentRecord]()) { $0[$1.sessionId] = $1 }
            let removed = Set(try Row.fetchAll(db, sql: "SELECT sessionId, workspaceId FROM session_removal").map {
                "\($0["sessionId"] as String)|\($0["workspaceId"] as Int64)"
            })
            var sql = "SELECT id, cwd FROM session"
            var args: StatementArguments = []
            if let ids {
                sql += " WHERE id IN (\(databaseQuestionMarks(count: ids.count)))"
                args = StatementArguments(ids)
            }
            var changed = 0
            for row in try Row.fetchAll(db, sql: sql, arguments: args) {
                let id: String = row["id"]
                let old = existing[id]
                if old?.manual == true { continue }
                var assignment = matcher.assign(cwd: row["cwd"])
                if case .section(let ws, _) = assignment, removed.contains("\(id)|\(ws)") { assignment = .unsorted }
                switch assignment {
                case .unsorted:
                    if old != nil { try SessionAssignmentRecord.deleteOne(db, key: id); changed += 1 }
                case .section(let ws, let section):
                    let new = SessionAssignmentRecord(sessionId: id, workspaceId: ws, sectionId: section, manual: false)
                    if old != new { try new.upsert(db); changed += 1 }
                }
            }
            return changed
        }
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

    public func assignment(of id: SessionID) throws -> SessionAssignmentRecord? {
        try db.read { try SessionAssignmentRecord.fetchOne($0, key: id.rawValue) }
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
            try Row.fetchAll(db, sql: """
                SELECT cwd, COUNT(*) AS n FROM session
                WHERE cwd IS NOT NULL AND isRun = 0 AND id NOT IN (SELECT sessionId FROM session_assignment)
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
    public var dirty: Bool
    public var cacheTTL: String?
    public var lastResponseAt: Date?
    public var lastUsageJSON: String?
    /// The first user line's uuid: shared by a Session and its forks (ADR 0039).
    public var rootUuid: String?
    public var bornAt: Date?
    /// The transcript file and branch (Session search's preview and filter).
    public var path: String? = nil
    public var gitBranch: String? = nil

    public var sessionID: SessionID { SessionID(id) }
    public var displayName: String { title ?? firstPrompt ?? id }

    static let selectSQL = """
        SELECT s.id, s.title, substr(s.firstPrompt, 1, 160) AS firstPrompt, s.cwd, s.lastActivityAt,
               s.entrypointsSeen, s.dirty, s.cacheTTL, s.lastResponseAt, s.lastUsageJSON, s.rootUuid, s.bornAt,
               s.path, s.gitBranch
        FROM session s
        """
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
    public var workspaceId: Int64?
    public var sections: [Section] = []
    public var unsortedCount = 0
    /// Session counts per Workspace (for the switcher).
    public var sessionCounts: [Int64: Int] = [:]

    public init() {}
}

extension SessionIndexStore {
    /// Builds the sidebar for one Workspace. Used inside a GRDB `ValueObservation`.
    public static func sidebar(_ db: Database, workspaceId: Int64?) throws -> SidebarSnapshot {
        var snap = SidebarSnapshot()
        snap.workspaces = try WorkspaceRecord.order(Column("sortOrder"), Column("id")).fetchAll(db)
        let ws = workspaceId.flatMap { id in snap.workspaces.contains { $0.id == id } ? id : nil } ?? snap.workspaces.first?.id
        snap.workspaceId = ws
        snap.unsortedCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM session WHERE isRun = 0 AND id NOT IN (SELECT sessionId FROM session_assignment)") ?? 0
        for row in try Row.fetchAll(db, sql: """
            SELECT a.workspaceId, COUNT(*) AS n FROM session_assignment a JOIN session s ON s.id = a.sessionId
            WHERE s.isRun = 0 GROUP BY a.workspaceId
            """) {
            snap.sessionCounts[row["workspaceId"]] = row["n"]
        }
        guard let ws else { return snap }
        let sections = try SectionRecord.filter(Column("workspaceId") == ws).order(Column("sortOrder"), Column("id")).fetchAll(db)
        let summaries = try SessionSummary.fetchAll(db, sql: SessionSummary.selectSQL + """
             JOIN session_assignment a ON a.sessionId = s.id WHERE a.workspaceId = ? AND s.isRun = 0 ORDER BY s.lastActivityAt DESC, s.id
            """, arguments: [ws])
        let sectionOf = try Row.fetchAll(db, sql: "SELECT sessionId, sectionId FROM session_assignment WHERE workspaceId = ?", arguments: [ws])
            .reduce(into: [String: Int64]()) { $0[$1["sessionId"]] = $1["sectionId"] }
        let grouped = Dictionary(grouping: summaries) { sectionOf[$0.id] ?? -1 }
        snap.sections = sections.map { SidebarSnapshot.Section(record: $0, sessions: grouped[$0.id ?? -1] ?? []) }
        return snap
    }

    /// Unsorted Sessions, newest first. Fetched only while the Unsorted group is expanded.
    /// Every Session Session search can find (Automated runs excluded), most recent first, with where it's
    /// assigned (ADR 0046).
    public static func searchableSessions(_ db: Database, limit: Int = 20_000) throws -> [SearchableSession] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT s.id, s.title, substr(s.firstPrompt, 1, 300) AS firstPrompt, s.cwd, s.lastActivityAt,
                   s.entrypointsSeen, s.dirty, s.cacheTTL, s.lastResponseAt, s.lastUsageJSON, s.rootUuid, s.bornAt,
                   s.path, s.gitBranch, a.workspaceId AS assignedWorkspaceId, a.sectionId AS assignedSectionId
            FROM session s LEFT JOIN session_assignment a ON a.sessionId = s.id
            WHERE s.isRun = 0
            ORDER BY s.lastActivityAt DESC, s.id LIMIT ?
            """, arguments: [limit])
        return try rows.map {
            SearchableSession(summary: try SessionSummary(row: $0), workspaceId: $0["assignedWorkspaceId"],
                              sectionId: $0["assignedSectionId"])
        }
    }

    /// Every Section of every Workspace (Session search labels rows with their Section).
    public static func allSections(_ db: Database) throws -> [SectionRecord] {
        try SectionRecord.order(Column("workspaceId"), Column("sortOrder")).fetchAll(db)
    }

    public static func unsorted(_ db: Database, limit: Int) throws -> [SessionSummary] {
        try SessionSummary.fetchAll(db, sql: SessionSummary.selectSQL + """
             WHERE s.isRun = 0 AND s.id NOT IN (SELECT sessionId FROM session_assignment)
             ORDER BY s.lastActivityAt DESC, s.id LIMIT ?
            """, arguments: [limit])
    }
}
