import AppCore
import Foundation
import GRDB

/// A CLI login the app runs Sessions under: a name and a config folder (ADR 0109, glossary "Account").
public struct AccountRecord: Codable, Sendable, Equatable, Hashable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "account"
    /// The Default Account's row, made by the migration. It can't be removed.
    public static let defaultID: Int64 = 1
    public static let defaultName = "Default Account"

    public var id: Int64?
    public var name: String
    /// What is passed as `CLAUDE_CONFIG_DIR`, verbatim. Nil for the Default Account (variable unset).
    public var configDir: String?

    public init(id: Int64? = nil, name: String, configDir: String?) {
        self.id = id
        self.name = name
        self.configDir = configDir
    }

    public var isDefault: Bool { id == Self.defaultID }
    public var config: ClaudeConfigFolder { ClaudeConfigFolder(path: configDir) }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

extension SessionIndexStore {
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
    public func addAccount(name: String, folder: String) throws -> AccountRecord {
        guard let path = ClaudeConfigFolder.storedPath(folder) else { throw AccountError.notAbsolute }
        return try db.write { db in
            guard try AccountRecord.filter(Column("configDir") == path).fetchCount(db) == 0 else { throw AccountError.folderInUse }
            var account = AccountRecord(name: name, configDir: path)
            try account.insert(db)
            return account
        }
    }

    public func renameAccount(_ id: Int64, to name: String) throws {
        try db.write { try $0.execute(sql: "UPDATE account SET name = ? WHERE id = ?", arguments: [name, id]) }
    }

    /// Removes our row only; the folder and its login stay. Its Workspaces go back to the Default Account.
    public func removeAccount(_ id: Int64) throws {
        guard id != AccountRecord.defaultID else { throw AccountError.defaultAccount }
        try db.write { db in
            try db.execute(sql: "UPDATE workspace SET accountId = ? WHERE accountId = ?", arguments: [AccountRecord.defaultID, id])
            _ = try AccountRecord.deleteOne(db, key: id)
        }
    }

    public func setWorkspaceAccount(_ workspaceId: Int64, to accountId: Int64) throws {
        try db.write { db in
            guard try AccountRecord.exists(db, key: accountId) else { return }
            try db.execute(sql: "UPDATE workspace SET accountId = ? WHERE id = ?", arguments: [accountId, workspaceId])
        }
    }
}
