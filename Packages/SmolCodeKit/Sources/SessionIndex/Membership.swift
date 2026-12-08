import AppCore
import Foundation
import GRDB

// How Sessions get into a Workspace (workspaces.md, "Membership"; ADR 0049, 0128).

/// Which Sessions a Workspace holds besides its assignments: a strategy (the design pattern), one type per rule.
/// A Workspace stores its rule's `id` in `workspace.membership`; `MembershipRules.all` is the registry, and
/// `Membership.with` merges whatever each rule adds into one `membership` clause. What a rule adds is computed
/// when read and never stored, so turning it off or removing a folder takes those Sessions away again.
public protocol MembershipRule: Sendable {
    /// Stored in `workspace.membership`: never change it once shipped.
    var id: String { get }
    /// Selects `sessionId, workspaceId, sectionId, depth` for the Sessions this rule would add, for any Workspace;
    /// only rows of Workspaces using the rule are kept. Nil: the rule adds nothing. Assigned and excluded Sessions
    /// are dropped later; a Session several Workspaces claim goes to the highest `depth`, then the first Workspace.
    var candidatesSQL: String? { get }
}

/// Only Sessions started in the app, imported or moved (ADR 0049). The default.
public struct ChosenSessions: MembershipRule {
    public init() {}
    public var id: String { "chosen" }
    public var candidatesSQL: String? { nil }
}

/// Also every Session whose folder is inside one of the Workspace's repo Sections, the deepest one: the terminal's
/// and the desktop app's (ADR 0128, "Show Sessions from other apps"). Scripted runs (`sdk-*` entrypoints) aren't
/// added; they stay in Session search.
public struct SessionsInFolders: MembershipRule {
    public init() {}
    public var id: String { "folders" }
    public var candidatesSQL: String? {
        """
        SELECT s.id AS sessionId, sec.workspaceId AS workspaceId, sec.id AS sectionId, length(sec.repoPath) AS depth
        FROM session s JOIN section sec ON sec.kind = 'repo' AND sec.repoPath IS NOT NULL
             AND (s.cwd = sec.repoPath OR substr(s.cwd, 1, length(sec.repoPath) + 1) = sec.repoPath || '/')
        WHERE s.entrypoint IS NULL OR s.entrypoint NOT LIKE 'sdk-%'
        """
    }
}

extension MembershipRule where Self == ChosenSessions {
    public static var chosen: ChosenSessions { ChosenSessions() }
}

extension MembershipRule where Self == SessionsInFolders {
    public static var folders: SessionsInFolders { SessionsInFolders() }
}

/// The registry of membership rules. A new rule is a new type added here.
public enum MembershipRules {
    public static let all: [any MembershipRule] = [ChosenSessions(), SessionsInFolders()]

    /// The rule stored as `id`; an unknown id (from a newer version) reads as `ChosenSessions`.
    public static func named(_ id: String) -> any MembershipRule { all.first { $0.id == id } ?? ChosenSessions() }
}

enum Membership {
    /// A `WITH` clause defining `membership(sessionId, workspaceId, sectionId, manual)`: every Session's Workspace
    /// and Section, assigned (`manual` 1) or added by its Workspace's rule (0). At most one row per Session.
    /// Prefix it to a query that reads `membership`.
    static let with: String = {
        let candidates = MembershipRules.all.compactMap { rule in
            rule.candidatesSQL.map { sql in
                "SELECT c.* FROM (\(sql)) c JOIN workspace w ON w.id = c.workspaceId WHERE w.membership = '\(rule.id)'"
            }
        }
        guard !candidates.isEmpty else {
            return "WITH membership AS (SELECT sessionId, workspaceId, sectionId, 1 AS manual FROM session_assignment) "
        }
        return """
            WITH membership_candidate AS (\(candidates.joined(separator: " UNION ALL "))),
            membership_ranked AS (
                SELECT c.sessionId, c.workspaceId, c.sectionId,
                       ROW_NUMBER() OVER (PARTITION BY c.sessionId ORDER BY c.depth DESC, w.sortOrder, w.id, c.sectionId) AS rank
                FROM membership_candidate c JOIN workspace w ON w.id = c.workspaceId
                WHERE c.sessionId NOT IN (SELECT sessionId FROM session_assignment)
                  AND NOT EXISTS (SELECT 1 FROM session_exclusion x WHERE x.sessionId = c.sessionId AND x.workspaceId = c.workspaceId)
            ),
            membership AS (
                SELECT sessionId, workspaceId, sectionId, 1 AS manual FROM session_assignment
                UNION ALL SELECT sessionId, workspaceId, sectionId, 0 AS manual FROM membership_ranked WHERE rank = 1
            )

            """
    }()

    static func registerMigrations(_ m: inout DatabaseMigrator) {
        m.registerMigration("v18-membership-rules") { db in
            try db.alter(table: "workspace") { t in
                t.add(column: "membership", .text).notNull().defaults(to: ChosenSessions().id)
            }
            // Sessions taken out of a Workspace its rule would add them to. Like `session_assignment`, no foreign
            // key to `session`: the index may be rebuilt, this is user data.
            try db.create(table: "session_exclusion") { t in
                t.column("sessionId", .text).notNull()
                t.column("workspaceId", .integer).notNull().references("workspace", onDelete: .cascade)
                t.primaryKey(["sessionId", "workspaceId"])
            }
        }
    }
}

extension SessionIndexStore {
    public func setMembership(_ rule: some MembershipRule, of workspaceId: Int64) throws {
        try db.write { try $0.execute(sql: "UPDATE workspace SET membership = ? WHERE id = ?", arguments: [rule.id, workspaceId]) }
    }
}
