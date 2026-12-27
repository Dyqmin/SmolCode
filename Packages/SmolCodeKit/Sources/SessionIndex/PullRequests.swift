import AppCore
import Foundation
import GRDB

/// One of a Session's pull requests, with what GitHub last said about it (ADR 0177).
public struct SessionPullRequest: Sendable, Equatable, Decodable, FetchableRecord {
    public var sessionId: String
    public var url: String
    public var repository: String
    public var number: Int
    /// `link` (a `pr-link` line of the Session's own) or `branch` (found by a branch the Session was on).
    public var source: String
    public var seenAt: Date?
    /// GitHub's last answer as the app stored it (a `PullRequestStatus` in JSON, Git module); nil before the first.
    public var status: String?
}

/// What GitHub last said about a pull request, by URL (ADR 0177). The app's own cache: rebuilt by asking again.
public struct PullRequestCacheRecord: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "pull_request"
    public var url: String
    /// `open`, `merged` or `closed`: merged and closed PRs aren't asked about again.
    public var state: String
    public var fetchedAt: Date
    public var json: String

    public init(url: String, state: String, fetchedAt: Date, json: String) {
        self.url = url
        self.state = state
        self.fetchedAt = fetchedAt
        self.json = json
    }
}

/// A Session that was on branches, for the lookup of PRs it didn't open itself (ADR 0177).
public struct BranchSession: Sendable, Equatable {
    public var id: String
    public var cwd: String?
    public var branches: [String]
    public var createdAt: Date?
}

extension SessionIndexStore {
    /// A fork's copy of its parent's `pr-link` line is the parent's PR. The desktop app's forks keep the parent's
    /// `sessionId` on copied lines, so the indexer skips them; a CLI fork rewrites it, so a link an older member of
    /// the family has at the same time is left out here (ADR 0177).
    private static let pullRequestsSQL = """
        SELECT p.sessionId, p.url, p.repository, p.number, p.source, p.seenAt, c.json AS status
        FROM session_pr p LEFT JOIN pull_request c ON c.url = p.url
        WHERE NOT (p.source = 'link' AND EXISTS (
            SELECT 1 FROM session_pr q JOIN session o ON o.id = q.sessionId JOIN session me ON me.id = p.sessionId
            WHERE q.url = p.url AND q.seenAt = p.seenAt AND q.sessionId != p.sessionId
              AND o.rootUuid = me.rootUuid AND o.bornAt < me.bornAt))
        """

    /// Every Session's pull requests, in the order the Session came to them (the sidebar's badge and popover).
    public static func sessionPullRequests(_ db: Database) throws -> [SessionPullRequest] {
        try SessionPullRequest.fetchAll(db, sql: pullRequestsSQL + " ORDER BY p.sessionId, p.seenAt, p.rowid")
    }

    /// One Session's pull requests, in the order it came to them.
    public func pullRequests(of id: SessionID) throws -> [SessionPullRequest] {
        try db.read { db in
            try SessionPullRequest.fetchAll(db, sql: Self.pullRequestsSQL + " AND p.sessionId = ? ORDER BY p.seenAt, p.rowid",
                                            arguments: [id.rawValue])
        }
    }

    /// The cache's rows, without their answers: what's known, how old, and what's final.
    public func cachedPullRequestStates() throws -> [String: (state: String, fetchedAt: Date)] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT url, state, fetchedAt FROM pull_request").reduce(into: [:]) {
                $0[$1["url"]] = (state: $1["state"], fetchedAt: $1["fetchedAt"])
            }
        }
    }

    /// Stores GitHub's answers. An unchanged answer only moves `fetchedAt`, a column the Sessions' list doesn't read,
    /// so its observers don't run again.
    public func savePullRequests(_ rows: [PullRequestCacheRecord]) throws {
        guard !rows.isEmpty else { return }
        try db.write { db in
            for row in rows {
                if let old = try PullRequestCacheRecord.fetchOne(db, key: row.url), old.json == row.json, old.state == row.state {
                    try db.execute(sql: "UPDATE pull_request SET fetchedAt = ? WHERE url = ?", arguments: [row.fetchedAt, row.url])
                } else {
                    try row.upsert(db)
                }
            }
        }
    }

    /// Sessions that were on a branch, with their folder (whose `origin` says where to look): those active since a
    /// date, or the ones named.
    public func branchSessions(activeSince: Date = .distantPast, ids: [String]? = nil) throws -> [BranchSession] {
        try db.read { db in
            let only = ids.map { " AND id IN (\(databaseQuestionMarks(count: $0.count)))" } ?? ""
            return try Row.fetchAll(db, sql: """
                SELECT id, cwd, branches, createdAt FROM session
                WHERE branches IS NOT NULL AND isRun = 0 AND isSideChat = 0 AND lastActivityAt >= ?\(only)
                ORDER BY lastActivityAt DESC
                """, arguments: StatementArguments([activeSince] as [any DatabaseValueConvertible] + (ids ?? []))).map { row in
                BranchSession(id: row["id"], cwd: row["cwd"],
                              branches: (row["branches"] as String? ?? "").split(separator: "\n").map(String.init),
                              createdAt: row["createdAt"])
            }
        }
    }

    /// Adds a branch a Session was on that its file doesn't name (Codex, ADR 0177).
    public func noteBranch(_ branch: String, of id: SessionID) throws {
        let known = try db.read { try String.fetchOne($0, sql: "SELECT branches FROM session WHERE id = ?", arguments: [id.rawValue]) }
        guard !(known ?? "").split(separator: "\n").contains(Substring(branch)) else { return }
        try db.write { db in
            try db.execute(sql: "UPDATE session SET branches = COALESCE(branches || char(10), '') || ? WHERE id = ?",
                           arguments: [branch, id.rawValue])
        }
    }

    /// Adds PRs found by a Session's branches. One the Session already has keeps its source; a Session gone since
    /// is skipped.
    public func bindBranchPullRequests(_ rows: [SessionPullRequestRecord]) throws {
        guard !rows.isEmpty else { return }
        try db.write { db in
            for r in rows {
                try db.execute(sql: """
                    INSERT OR IGNORE INTO session_pr (sessionId, url, repository, number, source, seenAt)
                    SELECT ?, ?, ?, ?, 'branch', ? WHERE EXISTS (SELECT 1 FROM session WHERE id = ?)
                    """, arguments: [r.sessionId, r.url, r.repository, r.number, r.seenAt, r.sessionId])
            }
        }
    }
}
