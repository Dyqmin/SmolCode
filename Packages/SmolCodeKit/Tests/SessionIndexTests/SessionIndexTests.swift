import AppCore
import Foundation
import GRDB
import ReadModel
import TestFixtures
import Testing
@testable import SessionIndex

/// A writable copy of the fixture `projects` tree, so tests can append, rewrite and delete.
final class ProjectsCopy {
    let root: URL
    let projects: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "index-\(UUID().uuidString)")
        projects = root.appending(path: "projects")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Fixtures.claudeHome.appending(path: "projects"), to: projects)
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    func transcript(_ scenario: String, cwd: String) -> URL {
        let m = Fixtures.manifest
        let encoded = String(m.cwds[cwd]!.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return projects.appending(path: "\(encoded)/\(m.sessions[scenario]!).jsonl")
    }

    func append(_ line: String, to url: URL) throws {
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        try h.write(contentsOf: Data((line + "\n").utf8))
        try h.close()
    }
}

private let m = Fixtures.manifest
private let topLevelTranscripts = 8  // every scenario except `rewritten`; subagent files don't count

private func prompt(_ text: String, uuid: String, cwd: String) -> String {
    #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"\#(uuid)","timestamp":"2026-11-21T10:00:00.000Z","entrypoint":"sdk-cli","cwd":"\#(cwd)","sessionId":"x","message":{"role":"user","content":"\#(text)"},"promptSource":"typed"}"#
}

struct SessionIndexTests {
    @Test func inMemoryStoreMigrates() throws {
        let store = try SessionIndexStore()
        let tables = try store.db.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type='table'") }
        #expect(tables.contains("session"))
        #expect(tables.contains("prompt_fts"))
    }

    @Test func coldScanQuickIndexesEverySession() async throws {
        let copy = try ProjectsCopy()
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        let stats = try await indexer.scan()
        #expect(stats.added == topLevelTranscripts)
        let sessions = try indexer.store.sessions()
        #expect(sessions.count == topLevelTranscripts)
        #expect(sessions.allSatisfy { $0.dirty })

        let basic = try #require(try indexer.store.session(SessionID(m.sessions["basic"]!)))
        #expect(basic.cwd == m.cwds["repoA"])
        #expect(basic.title == "auth test fix" || basic.title == "Fix failing auth test" || basic.title == "auth-fixer")
        #expect(basic.firstPrompt != nil)
        #expect(basic.readOffset == 0)
    }

    @Test func firstOpenBuildsOutlineWhileIndexing() async throws {
        let copy = try ProjectsCopy()
        let url = copy.transcript("basic", cwd: "repoA")
        try copy.append(#"{"type":"unknown-test-type"}"#, to: url)
        try copy.append(prompt("after unknown", uuid: "last", cwd: "/tmp"), to: url)
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        let id = SessionID(m.sessions["basic"]!)
        let empty = TranscriptOutlineBuilder(includeUnsupported: true, splitErrors: true)
        let outline = try #require(try await indexer.consumeForDisplay(id, fileURL: url, outline: empty))
        var expected = empty
        try TranscriptFileReader(fileURL: url).extendOutline(&expected)
        #expect(outline.rows == expected.rows)
        #expect(outline.readOffset == expected.readOffset)
        let record = try #require(try indexer.store.session(id))
        #expect(!record.dirty)
        #expect(record.readOffset == Int64(expected.readOffset))
        #expect(try await indexer.consumeForDisplay(id, fileURL: url, outline: empty) == nil)
    }

    @Test func warmScanOnlyStatsFiles() async throws {
        let copy = try ProjectsCopy()
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        try await indexer.consumeDirty()
        let warm = try await indexer.scan()
        #expect(warm.statted == topLevelTranscripts)
        #expect(warm.unchanged == topLevelTranscripts)
        #expect(warm.added == 0 && warm.markedDirty == 0 && warm.rescanned == 0)
    }

    @Test func consumeFillsPromptsAndOffsets() async throws {
        let copy = try ProjectsCopy()
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        let count = try await indexer.consumeDirty()
        #expect(count == topLevelTranscripts)
        for s in try indexer.store.sessions() {
            #expect(!s.dirty)
            if s.id == m.sessions["partial"] { #expect(s.readOffset < s.size) } else { #expect(s.readOffset == s.size) }
        }
        let hits = try indexer.store.searchPrompts("payment")
        #expect(hits.contains { $0.sessionId == m.sessions["compaction"] })
        // Compact summaries are not prompts.
        #expect(try indexer.store.searchPrompts("continued from a previous").isEmpty)
    }

    @Test func lastResponseAndUsageComeFromTheMainThread() async throws {
        let copy = try ProjectsCopy()
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        let id = SessionID(m.sessions["compaction"]!)
        let full = try #require(try await indexer.consume(id))
        // The last reply wrote 3,000 tokens to the 5-minute cache: that's the context and the TTL.
        #expect(full.cacheTTL == "5m")
        #expect(full.lastResponseAt != nil && full.lastResponseAt == full.lastCacheWriteAt)
        let usage = try JSONDecoder().decode(Usage.self, from: Data(try #require(full.lastUsageJSON).utf8))
        #expect(ContextUsage.tokens(of: usage) == 3003)
        // The sidebar and Session search get the ratio only.
        let ratio = { try indexer.store.db.read { try SessionIndexStore.searchableSessions($0).first { $0.id == id.rawValue }?.summary.cacheHitRatio } }
        #expect(try ratio() == CacheWarmth.hitRatio(usage))
        func store(_ usage: String?) throws {
            try indexer.store.db.write { try $0.execute(sql: "UPDATE session SET lastUsageJSON = ? WHERE id = ?", arguments: [usage, id.rawValue]) }
        }
        var warm = usage
        warm.cacheReadInputTokens = 1000
        try store(String(decoding: JSONEncoder().encode(warm), as: UTF8.self))
        #expect(try ratio() == CacheWarmth.hitRatio(warm))
        for unusable in [nil, "", "{"] {
            try store(unusable)
            #expect(try ratio() == nil)
        }
    }

    @Test func promptHistoryFiltersByProject() async throws {
        let copy = try ProjectsCopy()
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        _ = try await indexer.consumeDirty()
        let store = indexer.store
        let all = try store.recentPrompts(limit: 500)
        #expect(!all.isEmpty)
        // Newest first, and a repeated prompt shows once.
        #expect(zip(all, all.dropFirst()).allSatisfy { ($0.timestamp ?? .distantPast) >= ($1.timestamp ?? .distantPast) })
        #expect(Set(all.map(\.text)).count == all.count)
        // One project: its folder and subfolders only (repo-a/packages/web counts as repo-a).
        let repoA = m.cwds["repoA"]!
        let scoped = try store.recentPrompts(limit: 500, cwdPrefix: repoA)
        #expect(!scoped.isEmpty && scoped.count < all.count)
        #expect(scoped.allSatisfy { $0.cwd == repoA || $0.cwd!.hasPrefix(repoA + "/") })
        #expect(try store.searchPrompts("payment", cwdPrefix: m.cwds["repoB"]!).isEmpty)
        #expect(!(try store.searchPrompts("payment", cwdPrefix: repoA)).isEmpty)
    }

    @Test func titlesLatestWinsAfterFullRead() async throws {
        let copy = try ProjectsCopy()
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        let quick = try #require(try indexer.store.session(SessionID(m.sessions["basic"]!)))
        let full = try #require(try await indexer.consume(SessionID(m.sessions["basic"]!)))
        #expect(quick.title == full.title)
        #expect(quick.titleSource == full.titleSource)
    }

    @Test func appendedBytesAreReadIncrementally() async throws {
        let copy = try ProjectsCopy()
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        try await indexer.consumeDirty()
        let url = copy.transcript("mixed", cwd: "repoB")
        let id = SessionID(m.sessions["mixed"]!)
        let before = try #require(try indexer.store.session(id))

        try copy.append(prompt("zebra crossing refactor", uuid: "new-1", cwd: m.cwds["repoB"]!), to: url)
        let stats = try await indexer.filesChanged([url])
        #expect(stats.markedDirty == 1)
        #expect(try indexer.store.session(id)?.dirty == true)

        let after = try #require(try await indexer.consume(id))
        #expect(after.readOffset > before.readOffset)
        #expect(after.readOffset == after.size)
        #expect(try indexer.store.searchPrompts("zebra").map(\.sessionId) == [id.rawValue])
        #expect(after.entrypointsSeen == "cli,sdk-cli")
    }

    /// A Session streaming elsewhere grows its file many times a second: once dirty, it isn't written again (each
    /// write re-runs every observation of the index) until it's consumed, but a rewrite is still caught.
    @Test func aDirtySessionIsNotWrittenAgainUntilConsumed() async throws {
        let copy = try ProjectsCopy()
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        try await indexer.consumeDirty()
        let url = copy.transcript("mixed", cwd: "repoB")
        let id = SessionID(m.sessions["mixed"]!)
        let line = prompt("zebra crossing refactor", uuid: "new-1", cwd: m.cwds["repoB"]!)

        try copy.append(line, to: url)
        #expect(try await indexer.filesChanged([url]).markedDirty == 1)
        try copy.append(line, to: url)
        let seenDirty = try await indexer.filesChanged([url])  // read once, found dirty, left alone
        #expect(seenDirty.statted == 1 && seenDirty.unchanged == 1)
        try copy.append(line, to: url)
        #expect(try await indexer.filesChanged([url]).statted == 0)  // not even read
        #expect(try indexer.store.session(id)?.size ?? 0 < Int64(FileStat.of(url)!.size))

        try Data(contentsOf: url).prefix(400).write(to: url, options: .atomic)  // a new inode
        #expect(try await indexer.filesChanged([url]).rescanned == 1)

        _ = try await indexer.consume(id)
        try copy.append(line, to: url)
        #expect(try await indexer.filesChanged([url]).markedDirty == 1)
    }

    /// The open Session is read at once: one write per change, not a dirty mark and a read after it.
    @Test func theOpenSessionIsReadInOneWrite() async throws {
        let copy = try ProjectsCopy()
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        try await indexer.consumeDirty()
        let url = copy.transcript("mixed", cwd: "repoB")
        let id = SessionID(m.sessions["mixed"]!)

        try copy.append(prompt("zebra crossing refactor", uuid: "new-1", cwd: m.cwds["repoB"]!), to: url)
        let stats = try await indexer.filesChanged([url], open: id)
        #expect(stats.consumed == 1 && stats.markedDirty == 0)
        let after = try #require(try indexer.store.session(id))
        #expect(!after.dirty && after.readOffset == after.size)
        #expect(try indexer.store.searchPrompts("zebra").map(\.sessionId) == [id.rawValue])
        #expect(try await indexer.filesChanged([url], open: id).consumed == 0)  // nothing new: no write

        // A new Session opened before its file exists is read in full as soon as it appears.
        let newID = UUID().uuidString.lowercased()
        let newURL = url.deletingLastPathComponent().appending(path: "\(newID).jsonl")
        try Data((prompt("quokka migration plan", uuid: "new-2", cwd: m.cwds["repoB"]!) + "\n").utf8).write(to: newURL)
        let created = try await indexer.filesChanged([newURL], open: SessionID(newID))
        #expect(created.added == 1 && created.consumed == 1)
        #expect(try indexer.store.session(SessionID(newID))?.dirty == false)
        #expect(try indexer.store.searchPrompts("quokka").map(\.sessionId) == [newID])
    }

    /// The sidebar reads the last activity to the minute (ADR 0174): all that shows, so an append doesn't change it.
    @Test func summariesReadTheLastActivityToTheMinute() async throws {
        let copy = try ProjectsCopy()
        let store = try SessionIndexStore()
        let indexer = SessionIndexer(store: store, sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        try await indexer.consumeDirty()
        let summaries = try await store.db.read { try SessionIndexStore.unsorted($0, limit: 50) }
        #expect(summaries.contains { $0.lastActivityAt != nil })
        for summary in summaries {
            let full = try #require(try store.session(summary.sessionID)).lastActivityAt
            #expect(summary.lastActivityAt == full.map { Date(timeIntervalSince1970: ($0.timeIntervalSince1970 / 60).rounded(.down) * 60) })
        }
    }

    @Test func nextStepIsKeptUntilTheNextPrompt() async throws {
        let copy = try ProjectsCopy()
        let store = try SessionIndexStore()
        let indexer = SessionIndexer(store: store, sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        try await indexer.consumeDirty()
        let url = copy.transcript("mixed", cwd: "repoB")
        let id = SessionID(m.sessions["mixed"]!)
        let wrap = #"{"parentUuid":"new-1","isSidechain":false,"type":"assistant","uuid":"w-1","timestamp":"2026-11-21T10:00:01.000Z","sessionId":"x","message":{"id":"mw","role":"assistant","content":[{"type":"tool_use","id":"tw","name":"mcp__ccd_turn__wrap_up","input":{"recap":"Fixed the parser.","ask":"Ship it?","blocked":true}}]}}"#

        try copy.append(prompt("go", uuid: "new-1", cwd: m.cwds["repoB"]!), to: url)
        try copy.append(wrap, to: url)
        try await indexer.filesChanged([url])
        let blocked = try #require(try await indexer.consume(id))
        #expect(blocked.nextStepRecap == "Fixed the parser.")
        #expect(blocked.nextStepBlocked)
        // Unsorted, it asks for nothing: no Workspace would show it.
        let unsorted = try await store.db.read { try SessionIndexStore.sidebar($0, workspaceId: nil) }
        #expect(!unsorted.blocked.contains(id.rawValue))
        let ws = try store.createWorkspace(name: "W", repos: [m.cwds["repoB"]!])
        let section = try #require(try await store.db.read { try SessionIndexStore.sidebar($0, workspaceId: ws.id) }.sections.first?.id)
        try store.moveSession(id, toSection: section)
        let snapshot = try await store.db.read { try SessionIndexStore.sidebar($0, workspaceId: nil) }
        #expect(snapshot.blocked.contains(id.rawValue))

        try copy.append(prompt("yes", uuid: "new-2", cwd: m.cwds["repoB"]!), to: url)
        try await indexer.filesChanged([url])
        let answered = try #require(try await indexer.consume(id))
        #expect(answered.nextStepRecap == nil)
        #expect(!answered.nextStepBlocked)
    }

    @Test func rewrittenFileIsRescanned() async throws {
        let copy = try ProjectsCopy()
        let folder = copy.projects.appending(path: "-Users-test-code-repo-a")
        let id = m.sessions["rewritten"]!
        let url = folder.appending(path: "\(id).jsonl")
        try FileManager.default.copyItem(at: Fixtures.rewrite.appending(path: "before.jsonl"), to: url)

        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        let first = try #require(try await indexer.consume(SessionID(id)))
        try indexer.store.markSeen(SessionID(id), upTo: UInt64(first.size))
        let promptsBefore = try await indexer.store.db.read { try PromptRecord.filter(Column("sessionId") == id).fetchCount($0) }

        // The CLI rewrites the file: a new, shorter file replaces the old one.
        let tmp = folder.appending(path: "tmp.new")
        try FileManager.default.copyItem(at: Fixtures.rewrite.appending(path: "after.jsonl"), to: tmp)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)

        let stats = try await indexer.filesChanged([url])
        #expect(stats.rescanned == 1)
        let reset = try #require(try indexer.store.session(SessionID(id)))
        #expect(reset.readOffset == 0)
        #expect(reset.lastSeenOffset <= reset.size)
        let again = try #require(try await indexer.consume(SessionID(id)))
        #expect(again.readOffset == again.size)
        let promptsAfter = try await indexer.store.db.read { try PromptRecord.filter(Column("sessionId") == id).fetchCount($0) }
        #expect(promptsAfter <= promptsBefore)
    }

    @Test func deletedFileIsRemoved() async throws {
        let copy = try ProjectsCopy()
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        try FileManager.default.removeItem(at: copy.transcript("errors", cwd: "repoB"))
        let stats = try await indexer.scan()
        #expect(stats.removed == 1)
        #expect(try indexer.store.session(SessionID(m.sessions["errors"]!)) == nil)
    }

    @Test func unsupportedAndRelocatedAreRecorded() async throws {
        let copy = try ProjectsCopy()
        let indexer = SessionIndexer(store: try SessionIndexStore(), sources: [ClaudeProjects(copy.projects)])
        try await indexer.scan()
        try await indexer.consumeDirty()
        let unknown = try indexer.store.unsupportedEntries(SessionID(m.sessions["unknown"]!))
        #expect(unknown.count == 2)
        let relocated = try #require(try indexer.store.session(SessionID(m.sessions["relocated"]!)))
        #expect(relocated.cwd == m.cwds["repoB"])
        #expect(relocated.relocated)
    }

    @Test func watcherReportsAppends() async throws {
        let copy = try ProjectsCopy()
        let url = copy.transcript("basic", cwd: "repoA")
        let (events, continuation) = AsyncStream<[URL]>.makeStream()
        let watcher = ProjectsWatcher(root: copy.projects, latency: 0.05) { continuation.yield($0) }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(300))
        try copy.append(prompt("hello", uuid: "w-1", cwd: m.cwds["repoA"]!), to: url)

        let found = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await batch in events where batch.contains(where: { $0.lastPathComponent == url.lastPathComponent }) {
                    return true
                }
                return false
            }
            group.addTask { try? await Task.sleep(for: .seconds(5)); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            continuation.finish()
            return first
        }
        #expect(found)
    }
}

/// Exit criterion 2 on this machine's real corpus. Opt-in (`INDEX_REAL_CORPUS=<db path>`); reads
/// `~/.claude/projects` read-only and writes the index only to the given path.
struct RealCorpusBenchmark {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["INDEX_REAL_CORPUS"] != nil))
    func coldAndWarmIndexOfRealCorpus() async throws {
        let dbPath = ProcessInfo.processInfo.environment["INDEX_REAL_CORPUS"]!
        try? FileManager.default.removeItem(atPath: dbPath)
        let projects = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/projects")
        let indexer = SessionIndexer(store: try SessionIndexStore(path: dbPath), sources: [ClaudeProjects(projects)])
        let clock = ContinuousClock()
        var quick = IndexStats()
        let quickTime = try await clock.measure { quick = try await indexer.scan() }
        var consumed = 0
        let fullTime = try await clock.measure { consumed = try await indexer.consumeDirty() }
        var warm = IndexStats()
        let warmTime = try await clock.measure { warm = try await indexer.scan() }
        let unsupported = try await indexer.store.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM unsupported_entry") ?? 0 }
        let prompts = try await indexer.store.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM prompt") ?? 0 }
        print("REAL CORPUS: quick pass \(quick.added) files in \(quickTime); full pass \(consumed) in \(fullTime); warm scan \(warm.statted) stats (\(warm.unchanged) unchanged) in \(warmTime); \(prompts) prompts, \(unsupported) unsupported lines")
        #expect(warm.added == 0)
    }
}
