import GRDB
import Testing
@testable import SessionIndex

@Test func inMemoryStoreOpensWithFTS5() throws {
    let store = try SessionIndexStore()
    try store.dbQueue.write { db in
        try db.execute(sql: "CREATE VIRTUAL TABLE probe USING fts5(text)")
    }
}
