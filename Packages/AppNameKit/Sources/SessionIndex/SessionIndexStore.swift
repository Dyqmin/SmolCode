import AppCore
import Foundation
import GRDB

/// The SQLite index (GRDB): sessions, offsets, FTS5 over prompts, Workspaces and Sections.
/// It is derived data. Deleting it costs a rescan, never user data, except Workspace assignments
/// (which only live here; see workspaces.md).
public final class SessionIndexStore: Sendable {
    public let dbQueue: DatabaseQueue

    public init(path: String) throws {
        dbQueue = try DatabaseQueue(path: path)
    }

    /// In-memory store for tests.
    public init() throws {
        dbQueue = try DatabaseQueue()
    }
}
