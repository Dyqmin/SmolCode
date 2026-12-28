import AppCore
import Foundation
import GRDB
import ReadModel

/// The SQLite index (GRDB): sessions, offsets, FTS5 over prompts, Workspaces and Sections.
/// It is derived data. Deleting it costs a rescan, never user data, except Workspace assignments and
/// `lastSeenOffset` (which only live here; see read-model.md and workspaces.md).
public final class SessionIndexStore: Sendable {
    public let db: any DatabaseWriter

    /// File-backed store (WAL, concurrent reads). The folder is created if needed.
    public init(path: String) throws {
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        var config = Configuration()
        config.busyMode = .timeout(5)  // a second window or instance waits instead of failing with SQLITE_BUSY
        db = try DatabasePool(path: path, configuration: config)
        try Self.migrator.migrate(db)
        try addMissingDefaultAccounts()
    }

    /// In-memory store for tests.
    public init() throws {
        db = try DatabaseQueue()
        try Self.migrator.migrate(db)
        try addMissingDefaultAccounts()
    }

    /// Versioned migrations. Never edit a shipped migration; add a new one.
    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1-sessions") { db in
            try db.create(table: "session") { t in
                t.primaryKey("id", .text)
                t.column("path", .text).notNull().unique()
                t.column("cwd", .text)
                t.column("encodedFolder", .text).notNull()
                t.column("title", .text)
                t.column("titleSource", .text)
                t.column("firstPrompt", .text)
                t.column("lastPrompt", .text)
                t.column("gitBranch", .text)
                t.column("createdAt", .datetime)
                t.column("lastActivityAt", .datetime)
                t.column("size", .integer).notNull()
                t.column("inode", .integer).notNull()
                t.column("mtime", .datetime).notNull()
                t.column("readOffset", .integer).notNull().defaults(to: 0)
                t.column("lastSeenOffset", .integer).notNull().defaults(to: 0)
                t.column("dirty", .boolean).notNull().defaults(to: true)
                t.column("entrypoint", .text)
                t.column("entrypointsSeen", .text)
                t.column("model", .text)
                t.column("lastUsageJSON", .text)
                t.column("cacheTTL", .text)
                t.column("lastCacheWriteAt", .datetime)
                t.column("relocated", .boolean).notNull().defaults(to: false)
            }
            try db.create(index: "session_lastActivity", on: "session", columns: ["lastActivityAt"])
            try db.create(index: "session_cwd", on: "session", columns: ["cwd"])

            try db.create(table: "prompt") { t in
                t.autoIncrementedPrimaryKey("rowid")
                t.column("sessionId", .text).notNull().indexed()
                    .references("session", onDelete: .cascade)
                t.column("uuid", .text)
                t.column("timestamp", .datetime)
                t.column("cwd", .text)
                t.column("text", .text).notNull()
            }
            try db.create(virtualTable: "prompt_fts", using: FTS5()) { t in
                t.synchronize(withTable: "prompt")
                t.tokenizer = .unicode61()
                t.column("text")
            }

            try db.create(table: "unsupported_entry") { t in
                t.column("sessionId", .text).notNull().indexed()
                    .references("session", onDelete: .cascade)
                t.column("offset", .integer).notNull()
                t.column("type", .text)
                t.primaryKey(["sessionId", "offset"])
            }
        }
        registerWorkspaceMigrations(&m)
        m.registerMigration("v3-last-response") { db in
            try db.alter(table: "session") { t in t.add(column: "lastResponseAt", .datetime) }
            // Existing rows: the last cache write is the best guess until the file changes again.
            try db.execute(sql: "UPDATE session SET lastResponseAt = lastCacheWriteAt")
        }
        m.registerMigration("v4-session-mcp") { db in
            // The user's per-Session MCP choice (app-owned data, like Workspaces). Not read since ADR 0135
            // (switches are per folder); kept, as migrations never change.
            try db.create(table: "session_mcp") { t in
                t.primaryKey("sessionId", .text)
                t.column("selection", .text).notNull()
            }
        }
        m.registerMigration("v5-runs") { db in
            try db.alter(table: "session") { t in
                t.add(column: "isRun", .boolean).notNull().defaults(to: false)
                t.add(column: "runParentId", .text)
            }
            try db.create(index: "session_runParent", on: "session", columns: ["runParentId"])
            // Classify existing rows from their stored cwd (ADR 0036).
            for row in try Row.fetchAll(db, sql: "SELECT id, cwd FROM session WHERE cwd IS NOT NULL") {
                let id: String = row["id"]
                let run = RunClassifier.classify(cwd: row["cwd"])
                guard run.isRun else { continue }
                try db.execute(sql: "UPDATE session SET isRun = 1, runParentId = ? WHERE id = ?",
                               arguments: [run.parentId == id ? nil : run.parentId, id])
            }
        }
        m.registerMigration("v6-cli-events-not-prompts") { db in
            // Messages the CLI injects (task notifications, subagent hand-backs) were stored as the user's
            // prompts. Re-read every Session from the start: prompts and first prompts are rebuilt, user data
            // (Workspaces, assignments, lastSeenOffset, MCP choices) is kept.
            try db.execute(sql: "DELETE FROM prompt")
            try db.execute(sql: "DELETE FROM unsupported_entry")
            try db.execute(sql: "UPDATE session SET readOffset = 0, dirty = 1, firstPrompt = NULL, gitBranch = NULL")
        }
        m.registerMigration("v7-forks") { db in
            try db.alter(table: "session") { t in
                t.add(column: "rootUuid", .text)
                t.add(column: "bornAt", .datetime)
            }
            try db.create(index: "session_rootUuid", on: "session", columns: ["rootUuid"])
            try db.create(index: "prompt_uuid", on: "prompt", columns: ["uuid"])
            // Re-read every Session once to fill them (user data is kept, as in v6).
            try db.execute(sql: "DELETE FROM prompt")
            try db.execute(sql: "DELETE FROM unsupported_entry")
            try db.execute(sql: "UPDATE session SET readOffset = 0, dirty = 1, firstPrompt = NULL, gitBranch = NULL")
        }
        m.registerMigration("v8-system-reminders") { db in
            // Prompts were stored with the `<system-reminder>` blocks a client adds to them. Re-read every
            // Session once (user data is kept, as in v6).
            try db.execute(sql: "DELETE FROM prompt")
            try db.execute(sql: "DELETE FROM unsupported_entry")
            try db.execute(sql: "UPDATE session SET readOffset = 0, dirty = 1, firstPrompt = NULL, gitBranch = NULL")
        }
        m.registerMigration("v9-section-folders") { db in
            // A Section remembers the folder its last new Session used (ADR 0047).
            try db.alter(table: "section") { t in t.add(column: "defaultFolder", .text) }
            // Sessions the user removed from a Workspace: auto-assignment never puts them back there. User data,
            // so no foreign key to `session` (like `session_assignment`).
            try db.create(table: "session_removal") { t in
                t.column("sessionId", .text).notNull()
                t.column("workspaceId", .integer).notNull().references("workspace", onDelete: .cascade)
                t.primaryKey(["sessionId", "workspaceId"])
            }
        }
        m.registerMigration("v10-pasted-content") { db in
            // Prompts were stored with the desktop app's `<pasted_content>` tags. Re-read every Session once (user
            // data is kept, as in v6).
            try db.execute(sql: "DELETE FROM prompt")
            try db.execute(sql: "DELETE FROM unsupported_entry")
            try db.execute(sql: "UPDATE session SET readOffset = 0, dirty = 1, firstPrompt = NULL, gitBranch = NULL")
        }
        m.registerMigration("v11-workspace-membership") { db in
            // ADR 0049: a Workspace holds only Sessions started in the app or imported, so folder auto-assignment
            // is gone. Its rows go back to Unsorted, except Sessions the app ran headless (`sdk-cli`), which become
            // ordinary assignments. Removals only blocked auto-assignment, so they go too.
            try db.execute(sql: """
                UPDATE session_assignment SET manual = 1 WHERE manual = 0 AND sessionId IN
                  (SELECT id FROM session WHERE entrypoint = 'sdk-cli' OR entrypointsSeen LIKE '%sdk-cli%')
                """)
            try db.execute(sql: "DELETE FROM session_assignment WHERE manual = 0")
            try db.drop(table: "session_removal")
        }
        m.registerMigration("v12-side-chats") { db in
            // ADR 0074: side chats are forks, hidden from the sidebar. Re-read only Sessions that share their
            // rootUuid with another (every side chat is a fork); user data is kept, as in v6.
            try db.alter(table: "session") { t in
                t.add(column: "isSideChat", .boolean).notNull().defaults(to: false)
                t.add(column: "sideChatBranchUuid", .text)
            }
            let forks = "SELECT id FROM session WHERE rootUuid IN (SELECT rootUuid FROM session WHERE rootUuid IS NOT NULL GROUP BY rootUuid HAVING COUNT(*) > 1)"
            try db.execute(sql: "DELETE FROM prompt WHERE sessionId IN (\(forks))")
            try db.execute(sql: "DELETE FROM unsupported_entry WHERE sessionId IN (\(forks))")
            try db.execute(sql: "UPDATE session SET readOffset = 0, dirty = 1, firstPrompt = NULL, gitBranch = NULL WHERE id IN (\(forks))")
        }
        m.registerMigration("v13-mode-and-effort") { db in
            // ADR 0103: the controls under the composer show the Session's last mode and effort. Filled as
            // Sessions are read from now on; no re-read (older rows show the defaults until they change).
            try db.alter(table: "session") { t in
                t.add(column: "permissionMode", .text)
                t.add(column: "effort", .text)
            }
        }
        m.registerMigration("v14-accounts") { db in
            // ADR 0109: Accounts, each a CLI config folder; the Default Account (no folder: `~/.claude`) always
            // exists and every Workspace starts on it. No foreign key (SQLite can't add one with a non-NULL
            // default); `removeAccount` moves Workspaces back to the Default Account.
            try db.create(table: "account") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("configDir", .text).unique()
            }
            try db.execute(sql: "INSERT INTO account (id, name, configDir) VALUES (?, ?, NULL)",
                           arguments: [1, AccountRecord.defaultName])
            try db.alter(table: "workspace") { t in
                t.add(column: "accountId", .integer).notNull().defaults(to: 1)
            }
        }
        m.registerMigration("v15-prompt-quotes") { db in
            // ADR 0110: titles and stored prompts are the message without the quotes in front (`<!-- reply -->`,
            // `<!-- attach -->`). Re-read only Sessions with such a prompt; user data is kept, as in v6.
            let quoted = "SELECT DISTINCT sessionId FROM prompt WHERE text LIKE '<!-- %'"
            let ids = try String.fetchAll(db, sql: quoted)
            guard !ids.isEmpty else { return }
            let list = "SELECT value FROM json_each(?)"
            let json = String(data: try JSONEncoder().encode(ids), encoding: .utf8) ?? "[]"
            try db.execute(sql: "DELETE FROM prompt WHERE sessionId IN (\(list))", arguments: [json])
            try db.execute(sql: "DELETE FROM unsupported_entry WHERE sessionId IN (\(list))", arguments: [json])
            try db.execute(sql: "UPDATE session SET readOffset = 0, dirty = 1, firstPrompt = NULL, gitBranch = NULL WHERE id IN (\(list))",
                           arguments: [json])
        }
        m.registerMigration("v16-prompt-comments") { db in
            // ADR 0114: titles and stored prompts are the message without the code comments in front
            // ("In `path` at line N:"). Re-read only Sessions with such a prompt, as in v15.
            let commented = "SELECT DISTINCT sessionId FROM prompt WHERE text LIKE 'In `%'"
            let ids = try String.fetchAll(db, sql: commented)
            guard !ids.isEmpty else { return }
            let list = "SELECT value FROM json_each(?)"
            let json = String(data: try JSONEncoder().encode(ids), encoding: .utf8) ?? "[]"
            try db.execute(sql: "DELETE FROM prompt WHERE sessionId IN (\(list))", arguments: [json])
            try db.execute(sql: "DELETE FROM unsupported_entry WHERE sessionId IN (\(list))", arguments: [json])
            try db.execute(sql: "UPDATE session SET readOffset = 0, dirty = 1, firstPrompt = NULL, gitBranch = NULL WHERE id IN (\(list))",
                           arguments: [json])
        }
        m.registerMigration("v17-attached-excerpts") { db in
            // ADR 0117: `<!-- attach: /path:L17 -->` is a quote too; titles and stored prompts lose it. Re-read only
            // Sessions with such a prompt, as in v15.
            let attached = "SELECT DISTINCT sessionId FROM prompt WHERE text LIKE '<!-- attach: %'"
            let ids = try String.fetchAll(db, sql: attached)
            guard !ids.isEmpty else { return }
            let list = "SELECT value FROM json_each(?)"
            let json = String(data: try JSONEncoder().encode(ids), encoding: .utf8) ?? "[]"
            try db.execute(sql: "DELETE FROM prompt WHERE sessionId IN (\(list))", arguments: [json])
            try db.execute(sql: "DELETE FROM unsupported_entry WHERE sessionId IN (\(list))", arguments: [json])
            try db.execute(sql: "UPDATE session SET readOffset = 0, dirty = 1, firstPrompt = NULL, gitBranch = NULL WHERE id IN (\(list))",
                           arguments: [json])
        }
        Membership.registerMigrations(&m)
        m.registerMigration("v19-next-step") { db in
            // ADR 0144: the last turn's next step (recap, blocked). Filled as Sessions are read from now on; no
            // re-read, so an old Session left blocked doesn't start asking for attention.
            try db.alter(table: "session") { t in
                t.add(column: "nextStepRecap", .text)
                t.add(column: "nextStepBlocked", .boolean).notNull().defaults(to: false)
            }
        }
        m.registerMigration("v20-pull-requests") { db in
            // ADR 0177: a Session's pull requests (its own `pr-link` lines; PRs found by the branches it was on) and
            // what GitHub last said about them. Rows read before this catch up from `prOffset` on the idle pass,
            // without re-reading anything else (a full re-read would bring back old blocked next steps, v19).
            try db.alter(table: "session") { t in
                t.add(column: "branches", .text)
                t.add(column: "prOffset", .integer).notNull().defaults(to: 0)
            }
            try db.create(table: "session_pr") { t in
                t.column("sessionId", .text).notNull().references("session", onDelete: .cascade)
                t.column("url", .text).notNull()
                t.column("repository", .text).notNull()
                t.column("number", .integer).notNull()
                t.column("source", .text).notNull()
                t.column("seenAt", .datetime)
                t.primaryKey(["sessionId", "url"])
            }
            try db.create(table: "pull_request") { t in
                t.primaryKey("url", .text)
                t.column("state", .text).notNull()
                t.column("fetchedAt", .datetime).notNull()
                t.column("json", .text).notNull()
            }
        }
        m.registerMigration("v21-session-names") { db in
            // ADR 0187: names given in the app. Not a `session` column: the indexer writes whole rows from its own
            // copy, and drops the row of a missing file.
            try db.create(table: "session_name") { t in
                t.primaryKey("sessionId", .text)
                t.column("name", .text).notNull()
            }
        }
        m.registerMigration("v22-nested-sessions") { db in
            // ADR 0205: the app's own record of who started whom; the JSONL doesn't have it.
            try db.create(table: NestedSessionRecord.databaseTableName) { t in
                t.primaryKey("id", .text)
                t.column("parentId", .text).notNull().indexed()
                t.column("childId", .text)
                t.column("toolUseId", .text)
                t.column("startToolUseId", .text)
                t.column("kind", .text).notNull()
                t.column("state", .text).notNull()
                t.column("title", .text).notNull()
                t.column("name", .text).notNull()
                t.column("prompt", .text)
                t.column("background", .text)
                t.column("worktree", .boolean).notNull()
                t.column("model", .text)
                t.column("effort", .text)
                t.column("mode", .text)
                t.column("problem", .text)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: NestedNoteRecord.databaseTableName) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("parentId", .text).notNull().indexed()
                t.column("title", .text).notNull()
                t.column("text", .text).notNull()
                t.column("wakes", .boolean).notNull()
            }
        }
        m.registerMigration("v23-nested-forks") { db in  // ADR 0211
            try db.alter(table: "nested_session") { $0.add(column: "fork", .boolean).notNull().defaults(to: false) }
        }
        m.registerMigration("v24-harness") { db in  // ADR 0213
            try db.alter(table: "session") { t in
                t.add(column: "harness", .text).notNull().defaults(to: Harness.claudeCode.rawValue)
                t.add(column: "threadId", .text)
            }
            try db.create(table: HarnessThreadRecord.databaseTableName) { t in
                t.primaryKey("sessionId", .text)
                t.column("harness", .text).notNull()
                t.column("threadId", .text).notNull().unique()
            }
        }
        m.registerMigration("v25-codex-models") { db in
            // ADR 0214: Codex Sessions' model and effort, in lines read before without them.
            try db.execute(sql: "UPDATE session SET readOffset = 0, dirty = 1, firstPrompt = NULL, gitBranch = NULL WHERE harness = 'codex'")
        }
        m.registerMigration("v26-codex-pull-requests") { db in
            // ADR 0177: the PRs Codex Sessions opened, in lines read before without them (caught up like v20's).
            try db.execute(sql: "UPDATE session SET prOffset = 0 WHERE harness = 'codex'")
        }
        m.registerMigration("v27-context-fill") { db in
            try db.alter(table: "session") { t in
                t.add(column: "contextTokens", .integer)
                t.add(column: "contextWindow", .integer)
            }
            // In Codex's lines read before without it: they're read again, so what was read from them goes first.
            let codex = "SELECT id FROM session WHERE harness = 'codex'"
            try db.execute(sql: "DELETE FROM prompt WHERE sessionId IN (\(codex))")
            try db.execute(sql: "DELETE FROM unsupported_entry WHERE sessionId IN (\(codex))")
            try db.execute(sql: "UPDATE session SET readOffset = 0, dirty = 1, firstPrompt = NULL, gitBranch = NULL WHERE harness = 'codex'")
        }
        registerAccountsPerHarness(&m)
        m.registerMigration("v29-goal-titles") { db in
            // Sessions that start with a goal are named by its objective.
            try db.execute(sql: "UPDATE session SET firstPrompt = trim(substr(firstPrompt, 7)) WHERE firstPrompt LIKE '/goal _%'")
        }
        m.registerMigration("v30-threads-per-harness") { db in  // ADR 0235
            // SQLite can't drop the old uniqueness of `threadId` alone: the table is made again, with every row.
            try db.create(table: "harness_thread_new") { t in
                t.primaryKey("sessionId", .text)
                t.column("harness", .text).notNull()
                t.column("threadId", .text).notNull()
                t.uniqueKey(["harness", "threadId"])
            }
            try db.execute(sql: "INSERT INTO harness_thread_new (sessionId, harness, threadId) SELECT sessionId, harness, threadId FROM harness_thread")
            try db.drop(table: "harness_thread")
            try db.rename(table: "harness_thread_new", to: "harness_thread")
        }
        return m
    }
}

// MARK: - Queries

extension SessionIndexStore {
    public func session(_ id: SessionID) throws -> SessionRecord? {
        try db.read { try Self.session($0, id: id.rawValue) }
    }

    /// One row, with its statement compiled once per connection: the file watcher asks on every change.
    static func session(_ db: Database, id: String) throws -> SessionRecord? {
        try SessionRecord.fetchOne(db.cachedStatement(sql: "SELECT * FROM session WHERE id = ?"), arguments: [id])
    }

    /// Where a fork came from (ADR 0176), nil for a Session that isn't one and for side chats. No line says "forked
    /// from" (cli-facts, "Forks"), so the parent is the oldest older member of the family that has the fork's last
    /// copied prompt (a prompt an older member has too).
    public func forkOrigin(of id: SessionID) throws -> ForkOrigin? {
        try db.read { db in
            guard let me = try Self.session(db, id: id.rawValue), let root = me.rootUuid, !me.isSideChat else { return nil }
            let older = try Row.fetchAll(db, sql: "SELECT id, bornAt FROM session WHERE rootUuid = ? AND id != ? AND isSideChat = 0",
                                         arguments: [root, me.id])
                .map { (id: $0["id"] as String, born: $0["bornAt"] as Date?) }
                .filter { ForkFamilies.isOlder($0.born, $0.id, than: me.bornAt, me.id) }
                .sorted { ForkFamilies.isOlder($0.born, $0.id, than: $1.born, $1.id) }
            guard let oldest = older.first else { return nil }
            let rank = Dictionary(uniqueKeysWithValues: older.enumerated().map { ($1.id, $0) })
            // Each prompt's oldest holder.
            var holder: [String: String] = [:]
            let marks = databaseQuestionMarks(count: older.count)
            for row in try Row.fetchAll(db, sql: "SELECT sessionId, uuid FROM prompt WHERE uuid IS NOT NULL AND sessionId IN (\(marks))",
                                        arguments: StatementArguments(older.map(\.id))) {
                let uuid: String = row["uuid"], session: String = row["sessionId"]
                if let current = holder[uuid], rank[current]! <= rank[session]! { continue }
                holder[uuid] = session
            }
            let mine = try String.fetchAll(db, sql: "SELECT uuid FROM prompt WHERE sessionId = ? AND uuid IS NOT NULL ORDER BY rowid",
                                           arguments: [me.id])
            let parent = mine.last { holder[$0] != nil }.flatMap { holder[$0] } ?? oldest.id
            return ForkOrigin(parent: SessionID(parent), copiedPrompts: Set(holder.keys))
        }
    }

    /// Remembers which of the harness's conversations a Session started here is, before its file appears.
    public func noteThread(_ threadId: String, of id: SessionID, harness: Harness) throws {
        try db.write { try HarnessThreadRecord(sessionId: id.rawValue, harness: harness, threadId: threadId).upsert($0) }
    }

    /// The Sessions started here, by their harness and its ID for them: two harnesses may use the same ID.
    public func threadSessions() throws -> [Harness: [String: SessionID]] {
        try db.read { db in
            try HarnessThreadRecord.fetchAll(db).reduce(into: [:]) { $0[$1.harness, default: [:]][$1.threadId] = SessionID($1.sessionId) }
        }
    }

    /// All Sessions, most recent activity first.
    public func sessions() throws -> [SessionRecord] {
        try db.read {
            try SessionRecord.order(Column("lastActivityAt").desc, Column("id")).fetchAll($0)
        }
    }

    /// Full-text search over user prompts across all Sessions (prefix match on every word).
    /// Prompts matching `text` (FTS5, every word as a prefix), best first. `cwdPrefix` limits them to one
    /// project (its folder and anything under it).
    public func searchPrompts(_ text: String, limit: Int = 50, cwdPrefix: String? = nil) throws -> [PromptHit] {
        try db.read { try Self.searchPrompts($0, text, limit: limit, cwdPrefix: cwdPrefix) }
    }

    /// The same inside a read of the caller's: an async one is interrupted when its task is cancelled.
    public static func searchPrompts(_ db: Database, _ text: String, limit: Int = 50, cwdPrefix: String? = nil) throws -> [PromptHit] {
        guard let pattern = FTS5Pattern(matchingAllPrefixesIn: text) else { return [] }
        return try PromptHit.fetchAll(db, sql: """
            SELECT prompt.sessionId, prompt.uuid, prompt.timestamp, prompt.cwd, prompt.text
            FROM prompt JOIN prompt_fts ON prompt_fts.rowid = prompt.rowid
            WHERE prompt_fts MATCH ? \(cwdFilter(cwdPrefix)) \(notRuns) \(firstCopy)
            ORDER BY rank LIMIT ?
            """, arguments: StatementArguments([pattern] + cwdArguments(cwdPrefix) + [limit]))
    }

    /// The most recent prompts (prompt history with an empty query), newest first, repeats collapsed.
    public func recentPrompts(limit: Int = 50, cwdPrefix: String? = nil) throws -> [PromptHit] {
        try db.read { try Self.recentPrompts($0, limit: limit, cwdPrefix: cwdPrefix) }
    }

    public static func recentPrompts(_ db: Database, limit: Int = 50, cwdPrefix: String? = nil) throws -> [PromptHit] {
        try PromptHit.fetchAll(db, sql: """
            SELECT sessionId, uuid, MAX(timestamp) AS timestamp, cwd, text FROM prompt
            WHERE 1 \(cwdFilter(cwdPrefix)) \(notRuns)
            GROUP BY text ORDER BY timestamp DESC LIMIT ?
            """, arguments: StatementArguments(cwdArguments(cwdPrefix) + [limit]))
    }

    /// Automated runs repeat the user's prompts many times over (ADR 0038); history leaves them out.
    private static let notRuns = "AND prompt.sessionId NOT IN (SELECT id FROM session WHERE isRun = 1)"
    /// A fork repeats its parent's prompts with the same uuid (ADR 0039): keep one hit per uuid.
    private static let firstCopy = """
        AND (prompt.uuid IS NULL OR prompt.rowid = (SELECT MIN(p2.rowid) FROM prompt p2 WHERE p2.uuid = prompt.uuid))
        """

    private static func cwdFilter(_ prefix: String?) -> String {
        prefix == nil ? "" : "AND (prompt.cwd = ? OR prompt.cwd LIKE ? ESCAPE '\\')"
    }

    private static func cwdArguments(_ prefix: String?) -> [any DatabaseValueConvertible] {
        guard let prefix else { return [] }
        let escaped = prefix.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        return [prefix, escaped + "/%"]
    }

    public func unsupportedEntries(_ id: SessionID) throws -> [UnsupportedEntryRecord] {
        try db.read {
            try UnsupportedEntryRecord.filter(Column("sessionId") == id.rawValue).order(Column("offset")).fetchAll($0)
        }
    }

    /// Records that the user has seen the Session up to `offset`. Never moves back.
    public func markSeen(_ id: SessionID, upTo offset: ByteOffset) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE session SET lastSeenOffset = MAX(lastSeenOffset, ?) WHERE id = ?",
                           arguments: [Int64(offset), id.rawValue])
        }
    }
}
