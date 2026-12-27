import AppCore
import Foundation
import GRDB
import Testing
@testable import SessionIndex

/// A `projects` folder with hand-written transcripts (placeholder repositories only).
private final class Projects {
    let root = FileManager.default.temporaryDirectory.appending(path: "pr-index-\(UUID().uuidString)")
    var folder: URL { root.appending(path: "-work-webapp") }
    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func write(_ id: String, _ lines: [String]) throws -> URL {
        let url = folder.appending(path: "\(id).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        return url
    }
}

private func prompt(_ session: String, _ uuid: String, at time: String, branch: String?, text: String = "hi") -> String {
    let b = branch.map { #","gitBranch":"\#($0)""# } ?? ""
    return #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"\#(uuid)","timestamp":"2026-12-01T\#(time).000Z","cwd":"/work/webapp","sessionId":"\#(session)"\#(b),"message":{"role":"user","content":"\#(text)"},"promptSource":"typed","origin":{"kind":"human"}}"#
}

private func prLink(_ session: String, _ number: Int, at time: String) -> String {
    #"{"type":"pr-link","sessionId":"\#(session)","prNumber":\#(number),"prUrl":"https://github.com/acme/webapp/pull/\#(number)","prRepository":"acme/webapp","timestamp":"2026-12-01T\#(time).000Z"}"#
}

private func index(_ p: Projects) async throws -> SessionIndexStore {
    let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(p.root)])
    try await indexer.scan()
    try await indexer.consumeDirty()
    return indexer.store
}

private func links(_ store: SessionIndexStore, _ id: String) throws -> [Int] {
    try store.pullRequests(of: SessionID(id)).map(\.number)
}

struct PullRequestIndexTests {
    @Test func aSessionsOwnLinksAndBranchesAreIndexed() async throws {
        let p = try Projects()
        try p.write("s1", [prompt("s1", "u1", at: "10:00:00", branch: "HEAD"), prompt("s1", "u2", at: "10:01:00", branch: "feature/a"),
                           prLink("s1", 7, at: "10:02:00"), prLink("s1", 7, at: "10:02:01"),
                           prompt("s1", "u3", at: "10:03:00", branch: "feature/b"), prLink("s1", 9, at: "10:04:00")])
        let store = try await index(p)
        #expect(try links(store, "s1") == [7, 9])
        #expect(try store.session(SessionID("s1"))?.branchList == ["feature/a", "feature/b"])
        let first = try #require(try store.pullRequests(of: SessionID("s1")).first)
        #expect(first.source == "link")
        #expect(first.url == "https://github.com/acme/webapp/pull/7")
        #expect(first.status == nil)
    }

    @Test func forksDontListTheirParentsPullRequests() async throws {
        let p = try Projects()
        let parentLines = [prompt("parent", "u1", at: "10:00:00", branch: "feature/a"), prLink("parent", 7, at: "10:02:00")]
        try p.write("parent", parentLines)
        try await Task.sleep(for: .milliseconds(20))  // forks are younger
        // The desktop app's fork keeps the parent's sessionId on copied lines; the CLI's rewrites it.
        try p.write("desktop-fork", parentLines + [prompt("desktop-fork", "d1", at: "11:00:00", branch: "feature/a"),
                                                   prLink("desktop-fork", 8, at: "11:05:00")])
        try p.write("cli-fork", parentLines.map { $0.replacingOccurrences(of: "\"parent\"", with: "\"cli-fork\"") }
                    + [prompt("cli-fork", "c1", at: "12:00:00", branch: "feature/c")])
        let store = try await index(p)
        #expect(try links(store, "parent") == [7])
        #expect(try links(store, "desktop-fork") == [8])
        #expect(try links(store, "cli-fork") == [])
        #expect(try store.session(SessionID("desktop-fork"))?.branchList == ["feature/a"])
    }

    @Test func sessionsReadBeforeTheMigrationCatchUpWithoutReadingTheRestAgain() async throws {
        let p = try Projects()
        try p.write("s1", [prompt("s1", "u1", at: "10:00:00", branch: "feature/a", text: "first"), prLink("s1", 7, at: "10:02:00"),
                           prompt("s1", "u2", at: "10:03:00", branch: "feature/a", text: "second")])
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(p.root)])
        try await indexer.scan()
        try await indexer.consumeDirty()
        let store = indexer.store
        // As a row read before v20 looks: everything read, no PRs or branches.
        try await store.db.write { db in
            try db.execute(sql: "UPDATE session SET prOffset = 0, branches = NULL, title = 'Renamed'")
            try db.execute(sql: "DELETE FROM session_pr")
        }
        #expect(try links(store, "s1") == [])
        #expect(try await indexer.consumeDirty() == 1)
        #expect(try links(store, "s1") == [7])
        let row = try #require(try store.session(SessionID("s1")))
        #expect(row.branchList == ["feature/a"])
        #expect(row.prOffset == row.readOffset)
        #expect(row.title == "Renamed")  // nothing else was applied again
        let prompts = try await store.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM prompt WHERE sessionId = 's1'") }
        #expect(prompts == 2)
        #expect(try await indexer.consumeDirty() == 0)
    }

    @Test func aRewrittenTranscriptForgetsItsLinks() async throws {
        let p = try Projects()
        let url = try p.write("s1", [prompt("s1", "u1", at: "10:00:00", branch: "feature/a"), prLink("s1", 7, at: "10:02:00"),
                                     prompt("s1", "u2", at: "10:03:00", branch: "feature/a")])
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(p.root)])
        try await indexer.scan()
        try await indexer.consumeDirty()
        try Data((prompt("s1", "u1", at: "10:00:00", branch: "feature/z") + "\n").utf8).write(to: url)  // shorter: a rewrite
        try await indexer.scan()
        try await indexer.consumeDirty()
        #expect(try links(indexer.store, "s1") == [])
        #expect(try indexer.store.session(SessionID("s1"))?.branchList == ["feature/z"])
    }

    @Test func answersAndBranchPullRequestsAreStored() async throws {
        let p = try Projects()
        try p.write("s1", [prompt("s1", "u1", at: "10:00:00", branch: "feature/a"), prLink("s1", 7, at: "10:02:00")])
        let store = try await index(p)
        let pr7 = "https://github.com/acme/webapp/pull/7", pr8 = "https://github.com/acme/webapp/pull/8"
        try store.bindBranchPullRequests([
            SessionPullRequestRecord(sessionId: "s1", url: pr7, repository: "acme/webapp", number: 7, source: "branch", seenAt: Date()),
            SessionPullRequestRecord(sessionId: "s1", url: pr8, repository: "acme/webapp", number: 8, source: "branch", seenAt: Date()),
            SessionPullRequestRecord(sessionId: "gone", url: pr8, repository: "acme/webapp", number: 8, source: "branch", seenAt: Date()),
        ])
        let rows = try store.pullRequests(of: SessionID("s1"))
        #expect(rows.map(\.number) == [7, 8])
        #expect(rows.map(\.source) == ["link", "branch"])

        let t0 = Date(timeIntervalSince1970: 1_000), t1 = Date(timeIntervalSince1970: 2_000)
        try store.savePullRequests([PullRequestCacheRecord(url: pr7, state: "open", fetchedAt: t0, json: #"{"title":"A"}"#)])
        #expect(try store.pullRequests(of: SessionID("s1")).first?.status == #"{"title":"A"}"#)
        // An unchanged answer moves only `fetchedAt`, which the Sessions' list doesn't read.
        let observed = try await store.db.read { db in try SessionIndexStore.sessionPullRequests(db) }
        try store.savePullRequests([PullRequestCacheRecord(url: pr7, state: "open", fetchedAt: t1, json: #"{"title":"A"}"#)])
        #expect(try store.cachedPullRequestStates()[pr7]?.fetchedAt == t1)
        #expect(try await store.db.read { db in try SessionIndexStore.sessionPullRequests(db) } == observed)
        // The branch lookup's Sessions: recent, on a branch.
        let recent = try store.branchSessions(activeSince: Date(timeIntervalSince1970: 0))
        #expect(recent.map(\.id) == ["s1"])
        #expect(recent.first?.branches == ["feature/a"])
        #expect(try store.branchSessions(activeSince: Date()).isEmpty)
    }
}
