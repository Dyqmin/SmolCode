import AppCore
import Foundation
import GRDB
import TestFixtures
import Testing
@testable import SessionIndex

private let m = Fixtures.manifest

struct RunClassifierTests {
    @Test func scratchpadRunNamesItsParent() {
        let parent = "ca1d7292-f42a-43f0-8765-68631e762e9b"
        let r = RunClassifier.classify(cwd: "/private/tmp/claude-501/-Users-x-proj/\(parent)/scratchpad/trigger-wt")
        #expect(r == .init(isRun: true, parentId: parent))
    }

    @Test func tempFolderWithoutASessionIDIsAnOrphanRun() {
        #expect(RunClassifier.classify(cwd: "/tmp/eval-42") == .init(isRun: true, parentId: nil))
        #expect(RunClassifier.classify(cwd: "/var/folders/ab/xyz/T/run") == .init(isRun: true, parentId: nil))
    }

    @Test func ordinaryFoldersAreNotRuns() {
        #expect(!RunClassifier.classify(cwd: "/Users/test/code/repo-a").isRun)
        #expect(!RunClassifier.classify(cwd: "/Users/test/tmp/project").isRun)  // "tmp" elsewhere doesn't count
        #expect(!RunClassifier.classify(cwd: "/tmp").isRun)                     // the temp root itself
        #expect(!RunClassifier.classify(cwd: nil).isRun)
    }
}

struct RunStoreTests {
    /// Writes a one-prompt transcript with `cwd` into the projects copy and returns its Session ID.
    private func writeRun(in copy: ProjectsCopy, cwd: String, prompt: String) throws -> String {
        let id = UUID().uuidString.lowercased()
        let folder = copy.projects.appending(path: String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let line = #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"\#(UUID().uuidString)","timestamp":"2026-11-21T11:00:00.000Z","entrypoint":"claude-desktop","cwd":"\#(cwd)","sessionId":"\#(id)","message":{"role":"user","content":"\#(prompt)"},"promptSource":"typed"}"#
        try Data((line + "\n").utf8).write(to: folder.appending(path: "\(id).jsonl"))
        return id
    }

    @Test func runsAreHiddenFromTheSidebarAndHistory() async throws {
        let copy = try ProjectsCopy()
        let parent = m.sessions["basic"]!
        let run = try writeRun(in: copy, cwd: "/private/tmp/claude-501/-x/\(parent)/scratchpad/wt", prompt: "repeated by a run")
        let orphan = try writeRun(in: copy, cwd: "/tmp/eval-orphan", prompt: "orphan prompt")
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        try await indexer.consumeDirty()
        let store = indexer.store

        let snap = try await store.db.read { try SessionIndexStore.sidebar($0, workspaceId: nil) }
        let unsorted = try await store.db.read { try SessionIndexStore.unsorted($0, limit: 500) }
        #expect(!unsorted.contains { $0.id == run || $0.id == orphan })
        #expect(unsorted.contains { $0.id == parent })
        #expect(snap.unsortedCount == unsorted.count)

        // Session search lists every Session but Automated runs, with its assignment (ADR 0046).
        let searchable = try await store.db.read { try SessionIndexStore.searchableSessions($0) }
        #expect(!searchable.contains { $0.id == run || $0.id == orphan })
        #expect(searchable.contains { $0.id == parent && $0.workspaceId == nil && $0.summary.path != nil })

        let history = try store.recentPrompts(limit: 500).map(\.text)
        #expect(!history.contains("repeated by a run") && !history.contains("orphan prompt"))
        #expect(try store.searchPrompts("repeated").isEmpty)
    }

    @Test func migrationClassifiesExistingRows() throws {
        let db = try DatabaseQueue()
        try SessionIndexStore.migrator.migrate(db, upTo: "v4-session-mcp")
        let parent = "ca1d7292-f42a-43f0-8765-68631e762e9b"
        try db.write { db in
            for (id, cwd) in [(parent, "/Users/x/proj"), ("run-1", "/private/tmp/claude-501/-x/\(parent)/scratchpad/wt"),
                              ("orphan-1", "/tmp/elsewhere")] {
                try db.execute(sql: """
                    INSERT INTO session (id, path, cwd, encodedFolder, size, inode, mtime) VALUES (?, ?, ?, 'f', 0, 0, ?)
                    """, arguments: [id, "/p/\(id).jsonl", cwd, Date()])
            }
        }
        try SessionIndexStore.migrator.migrate(db)
        let rows = try db.read { try Row.fetchAll($0, sql: "SELECT id, isRun, runParentId FROM session ORDER BY id") }
            .reduce(into: [String: (Bool, String?)]()) { $0[$1["id"]] = ($1["isRun"], $1["runParentId"]) }
        #expect(rows[parent]?.0 == false)
        #expect(rows["run-1"]?.0 == true && rows["run-1"]?.1 == parent)
        #expect(rows["orphan-1"]?.0 == true && rows["orphan-1"]?.1 == nil)
    }
}
