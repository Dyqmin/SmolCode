import AppCore
import Foundation
import GRDB

/// A login of one harness that the app runs Sessions under: a name and the harness's folder (ADRs 0109, 0228, glossary "Account").
public struct AccountRecord: Codable, Sendable, Equatable, Hashable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "account"
    public static let defaultName = "Default Account"

    public var id: Int64?
    public var name: String
    public var harness: Harness
    /// The harness's folder, spelled as the user did. Nil for its Default Account: the folder it uses by itself.
    public var configDir: String?

    public init(id: Int64? = nil, harness: Harness, name: String, configDir: String?) {
        self.id = id
        self.harness = harness
        self.name = name
        self.configDir = configDir
    }

    /// Every harness has one (`addMissingDefaultAccounts`). It can't be removed.
    public var isDefault: Bool { configDir == nil }
    /// As it is before the rows are read. Claude Code's has always been row 1, and what the app keeps for it is kept under that.
    public static func `default`(_ harness: Harness) -> AccountRecord {
        AccountRecord(id: harness == .accountsBeforeCodex ? 1 : nil, harness: harness, name: defaultName, configDir: nil)
    }
    /// Under what the app keeps what belongs to this login.
    public var key: AccountKey { AccountKey(harness, account: isDefault ? nil : id) }
    /// Claude Code's folder.
    public var config: ClaudeConfigFolder { ClaudeConfigFolder(path: configDir) }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// The Account a Workspace's new Sessions of one harness start under. No row: the harness's Default Account.
struct WorkspaceAccountRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "workspace_account"
    var workspaceId: Int64
    var harness: Harness
    var accountId: Int64
}

extension SessionIndexStore {
    static func registerAccountsPerHarness(_ m: inout DatabaseMigrator) {
        m.registerMigration("v28-accounts-per-harness") { db in  // ADR 0228
            try db.alter(table: "account") { $0.add(column: "harness", .text).notNull().defaults(to: Harness.accountsBeforeCodex.rawValue) }
            for harness in Harness.allCases where harness != .accountsBeforeCodex {
                try db.execute(sql: "INSERT INTO account (harness, name, configDir) VALUES (?, ?, NULL)", arguments: [harness.rawValue, AccountRecord.defaultName])
            }
            try db.create(table: WorkspaceAccountRecord.databaseTableName) { t in
                t.column("workspaceId", .integer).notNull().references("workspace", onDelete: .cascade)
                t.column("harness", .text).notNull()
                t.column("accountId", .integer).notNull().references("account", onDelete: .cascade)
                t.primaryKey(["workspaceId", "harness"])
            }
            // `workspace.accountId` stays, unused: an older version of the app on the same index reads it.
            try db.execute(sql: """
                INSERT INTO workspace_account (workspaceId, harness, accountId)
                SELECT w.id, a.harness, a.id FROM workspace w JOIN account a ON a.id = w.accountId WHERE a.configDir IS NOT NULL
                """)
        }
    }

    /// A harness that's new since the index was made gets its Default Account when the index is opened: the migration above has run by then.
    func addMissingDefaultAccounts() throws {
        func missing(_ db: Database) throws -> [Harness] {
            let there = try String.fetchAll(db, sql: "SELECT harness FROM account WHERE configDir IS NULL")
            return Harness.allCases.filter { !there.contains($0.rawValue) }
        }
        guard try !db.read(missing).isEmpty else { return }
        try db.write { db in
            for harness in try missing(db) {
                var account = AccountRecord(harness: harness, name: AccountRecord.defaultName, configDir: nil)
                try account.insert(db)
            }
        }
    }

    /// Each Workspace's Accounts that aren't the default ones.
    static func workspaceAccounts(_ db: Database) throws -> [Int64: [Harness: Int64]] {
        try WorkspaceAccountRecord.fetchAll(db).reduce(into: [:]) { $0[$1.workspaceId, default: [:]][$1.harness] = $1.accountId }
    }

    public enum AccountError: Error, Equatable {
        /// The folder isn't an absolute path.
        case notAbsolute
        /// Another Account uses this folder.
        case folderInUse
        /// The Default Account can't be removed or pointed elsewhere.
        case defaultAccount
    }

    public func accounts() throws -> [AccountRecord] {
        try db.read { try AccountRecord.order(Column("id")).fetchAll($0) }
    }

    public func account(_ id: Int64) throws -> AccountRecord? {
        try db.read { try AccountRecord.fetchOne($0, key: id) }
    }

    /// Adds an Account for `folder` (stored as `ClaudeConfigFolder.storedPath`). Nothing is written to the folder.
    @discardableResult
    public func addAccount(_ harness: Harness, name: String, folder: String) throws -> AccountRecord {
        guard let path = ClaudeConfigFolder.storedPath(folder) else { throw AccountError.notAbsolute }
        return try db.write { db in
            guard try AccountRecord.filter(Column("configDir") == path).fetchCount(db) == 0 else { throw AccountError.folderInUse }
            var account = AccountRecord(harness: harness, name: name, configDir: path)
            try account.insert(db)
            return account
        }
    }

    public func renameAccount(_ id: Int64, to name: String) throws {
        try db.write { try $0.execute(sql: "UPDATE account SET name = ? WHERE id = ?", arguments: [name, id]) }
    }

    /// Removes our row only; the folder and its login stay. Its Workspaces go back to the Default Account.
    public func removeAccount(_ id: Int64) throws {
        try db.write { db in
            guard try AccountRecord.fetchOne(db, key: id)?.isDefault != true else { throw AccountError.defaultAccount }
            _ = try AccountRecord.deleteOne(db, key: id)
        }
    }

    /// For new Sessions of the Account's harness.
    public func setWorkspaceAccount(_ workspaceId: Int64, to accountId: Int64) throws {
        try db.write { db in
            guard let account = try AccountRecord.fetchOne(db, key: accountId) else { return }
            if account.isDefault {
                _ = try WorkspaceAccountRecord.deleteOne(db, key: ["workspaceId": workspaceId, "harness": account.harness.rawValue])
            } else {
                try WorkspaceAccountRecord(workspaceId: workspaceId, harness: account.harness, accountId: accountId).save(db)
            }
        }
    }
}
