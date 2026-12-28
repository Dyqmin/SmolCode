import AppCore
import Foundation
import GRDB
@testable import ReadModel
@testable import SessionIndex
import Testing

/// Codex's sessions in the index (ADR 0213), from synthetic files in the shape codex-cli 0.180.0 writes (codex-facts).
struct CodexIndexTests {
    static let a = "01a2b230-4836-7410-99df-429e538d9977", b = "01a2b230-6ef4-7850-9da6-1a09af872814"
    static let a2 = "01a2b230-5e24-7391-aec2-3fd42553ac64"

    let home = FileManager.default.temporaryDirectory.appending(path: "codex-home-\(UUID().uuidString)").resolvingSymlinksInPath()
    let store: SessionIndexStore
    let indexer: SessionIndexer

    init() throws {
        store = try SessionIndexStore()
        indexer = SessionIndexer(store: store, sources: [CodexHome(home)])
    }

    static func line(_ type: String, _ payload: String) -> String {
        #"{"timestamp":"2026-12-26T10:00:00.000Z","type":"\#(type)","payload":\#(payload)}"# + "\n"
    }
    static func meta(_ id: String, _ more: String = #""source":"vscode""#, cwd: String = "/Users/test/repo") -> String {
        line("session_meta", #"{"id":"\#(id)","cwd":"\#(cwd)","git":{"branch":"main"},\#(more)}"#)
    }
    static func prompt(_ id: String, _ text: String) -> String {
        line("event_msg", #"{"type":"item_completed","item":{"type":"UserMessage","id":"\#(id)","content":[{"type":"text","text":"\#(text)"}]}}"#)
    }

    @discardableResult
    func write(_ thread: String, file: String? = nil, day: String = "26", _ text: String) throws -> URL {
        let folder = home.appending(path: "sessions/2026/12/\(day)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "rollout-2026-12-\(day)T10-00-00-\(thread)\(file.map { "_" + $0 } ?? "").jsonl")
        try Data(text.utf8).write(to: url)
        return url
    }
    func base(_ file: String, _ end: Int) -> String { #""source":"vscode","history_base":{"thread_id":"\#(file)","end_byte_offset":\#(end)}"# }

    /// The app's `wrap_up` (ADR 0142): its recap is the status, and `blocked` waits for the user. A refused call leaves neither.
    @Test(arguments: [true, false]) func aNextStepIsKept(success: Bool) async throws {
        try write(Self.a, Self.meta(Self.a) + Self.prompt("p", "Fix it") + Self.line("event_msg", #"{"type":"item_completed","thread_id":"t","item":{"type":"DynamicToolCall","id":"w","namespace":"\#(AppToolNames.server("turn"))","tool":"wrap_up","arguments":{"recap":"Fixed.","ask":"Commit?","blocked":true},"status":"\#(success ? "completed" : "failed")","content_items":[],"success":\#(success)}}"#))
        try await indexer.scan()
        try await indexer.consumeDirty()
        let r = try #require(try store.session(SessionID(Self.a)))
        #expect(r.nextStepRecap == (success ? "Fixed." : nil))
        #expect(r.nextStepBlocked == success)
    }

    /// A fork is often open while its parent still works: what the fork took from the parent stays the same.
    @Test func aForkGoesOnWhileItsParentGrows() throws {
        let start = Self.meta(Self.a) + Self.prompt("p", "Fix it")
        let parent = try write(Self.a, start)
        let fork = try write(Self.b, Self.meta(Self.b, base(Self.a, start.utf8.count)))
        func append(_ text: String, to url: URL) throws {
            let file = try FileHandle(forWritingTo: url)
            try file.seekToEnd()
            try file.write(contentsOf: Data(text.utf8))
            try file.close()
        }
        let reader = TranscriptFileReader(fileURL: fork)
        let opened = try #require(reader.revision)
        try append(Self.prompt("q", "Parent goes on"), to: parent)
        #expect(reader.revision == opened)
        try append(Self.prompt("r", "Fork goes on"), to: fork)
        let grown = try #require(reader.revision)
        #expect(grown != opened && grown.continues(opened))
    }

    /// A PR opened with `gh pr create` is the Session's own, not a fork's of it, also in lines read before the app looked for them.
    @Test func aCreatedPullRequestIsTheSessions() async throws {
        let start = Self.meta(Self.a) + Self.prompt("p", "Open a PR") + Self.line("event_msg", #"{"type":"item_completed","thread_id":"\#(Self.a)","item":{"type":"CommandExecution","id":"c","command":["/bin/zsh","-lc","gh pr create --fill"],"parsed_cmd":[],"status":"completed","aggregated_output":"https://github.com/acme/webapp/pull/12\n","exit_code":0}}"#)
        try write(Self.a, start)
        try write(Self.b, Self.meta(Self.b, base(Self.a, start.utf8.count)) + Self.prompt("q", "Go on"))
        try await indexer.scan()
        try await indexer.consumeDirty()
        #expect(try store.pullRequests(of: SessionID(Self.a)).map(\.number) == [12])
        #expect(try store.pullRequests(of: SessionID(Self.a)).first?.source == "link")
        #expect(try store.pullRequests(of: SessionID(Self.b)).isEmpty)

        try store.noteBranch("feature/x", of: SessionID(Self.a))
        try store.noteBranch("feature/x", of: SessionID(Self.a))
        // What the migration leaves behind is caught up, and the noted branch stays.
        try await store.db.write { try $0.execute(sql: "DELETE FROM session_pr; UPDATE session SET prOffset = 0") }
        try await indexer.consumeDirty()
        #expect(try store.pullRequests(of: SessionID(Self.a)).map(\.number) == [12])
        #expect(try store.session(SessionID(Self.a))?.branchList == ["main", "feature/x"])
    }

    @Test func theUsersSessionsAreListedAndAutomatedOnesHidden() async throws {
        try write(Self.a, Self.meta(Self.a) + Self.prompt("p", "Fix it"))
        let hidden = [#""source":"exec""#, #""source":{"subagent":{"other":"guardian"}}"#,
                      #""source":{"subagent":{"thread_spawn":{"depth":1}}},"parent_thread_id":"\#(Self.a)""#]
        for (i, source) in hidden.enumerated() {
            let id = "01a2b230-0000-7000-8000-00000000000\(i)"
            // A subagent's file goes on with its parent's own first line.
            try write(id, Self.meta(id, source) + Self.meta(Self.a) + Self.prompt("h\(i)", "Hidden"))
        }
        try await indexer.scan()
        try await indexer.consumeDirty()
        let listed = try await store.db.read { try SessionIndexStore.unsorted($0, limit: 10) }
        #expect(listed.map(\.id) == [Self.a])
        #expect(listed.first?.harness == .codex)
        #expect(listed.first?.displayName == "Fix it")
        #expect(listed.first?.cwd == "/Users/test/repo")
        #expect(listed.first?.gitBranch == "main")
        #expect(try store.searchPrompts("fix").map(\.sessionId) == [Self.a])
        #expect(try store.searchPrompts("hidden").isEmpty)
    }

    @Test func theLastTurnsModelAndEffortAreKept() async throws {
        func turn(_ model: String, _ effort: String) -> String { Self.line("turn_context", #"{"cwd":"/Users/test/repo","model":"\#(model)","effort":"\#(effort)"}"#) }
        try write(Self.a, Self.meta(Self.a) + turn("m1", "low") + Self.prompt("p", "Fix it") + turn("m2", "ultra"))
        try await indexer.scan()
        try await indexer.consumeDirty()
        let record = try #require(try store.session(SessionID(Self.a)))
        #expect(record.model == "m2" && record.effort == "ultra")
    }

    @Test func aSessionStartedHereKeepsItsID() async throws {
        try store.noteThread(Self.a, of: SessionID("ours"), harness: .codex)
        let url = try write(Self.a, Self.meta(Self.a) + Self.prompt("p", "Hi"))
        try await indexer.filesChanged([url])
        let record = try #require(try store.session(SessionID("ours")))
        #expect(record.threadId == Self.a)
        #expect(try store.sessions().count == 1)
        #expect(try await indexer.scan().unchanged == 1)
    }

    /// Every Session keeps its thread through the migration, and from then on two harnesses can have the same ID (ADR 0235).
    @Test func threadsKeepTheirSessionsWhenTheKeyChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "threads-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "index.sqlite").path, rows = (0..<200).map { ("session-\($0)", "thread-\($0)") }
        do {
            let db = try DatabasePool(path: path)
            try SessionIndexStore.migrator.migrate(db, upTo: "v29-goal-titles")
            try db.write { db in
                for (session, thread) in rows {
                    try db.execute(sql: "INSERT INTO harness_thread (sessionId, harness, threadId) VALUES (?, 'codex', ?)", arguments: [session, thread])
                }
            }
            try db.close()
        }
        let store = try SessionIndexStore(path: path)
        #expect(try store.threadSessions() == [.codex: Dictionary(uniqueKeysWithValues: rows.map { ($1, SessionID($0)) })])
        // The other harness's with the same ID is another Session's.
        try store.noteThread("thread-1", of: SessionID("other"), harness: .claudeCode)
        #expect(try store.threadSessions()[.claudeCode] == ["thread-1": SessionID("other")] && store.threadSessions()[.codex]?["thread-1"] == SessionID("session-1"))
        // One Session has one thread, and one thread one Session.
        try store.noteThread("thread-new", of: SessionID("session-1"), harness: .codex)
        #expect(try store.threadSessions()[.codex]?["thread-1"] == nil && store.threadSessions()[.codex]?["thread-new"] == SessionID("session-1"))
        #expect(throws: (any Error).self) {
            try store.db.write { try $0.execute(sql: "INSERT INTO harness_thread (sessionId, harness, threadId) VALUES ('x', 'codex', 'thread-2')") }
        }
        // Opened again, nothing changes.
        #expect(try SessionIndexStore(path: path).threadSessions()[.codex]?.count == rows.count)
    }

    /// Another harness's Session with the same ID isn't the file's.
    @Test func aFilesSessionIsItsOwnHarnesss() async throws {
        try store.noteThread(Self.a, of: SessionID("theirs"), harness: .claudeCode)
        try store.noteThread(Self.a, of: SessionID("ours"), harness: .codex)
        try write(Self.a, Self.meta(Self.a) + Self.prompt("p", "Hi"))
        try await indexer.scan()
        #expect(try store.sessions().map(\.id) == ["ours"])
    }

    /// A new thread's file can be read before the app has stored which Session it is. Stored later, the row moves to that Session,
    /// and the scan goes on for every other file.
    @Test func aThreadReadBeforeItsSessionWasKnownMovesToIt() async throws {
        let first = "019a0000-0000-7000-8000-0000000000e1", second = "019a0000-0000-7000-8000-0000000000e2"
        _ = try write(first, Self.meta(first) + Self.prompt("m1", "One"))
        try await indexer.scan()
        try store.noteThread(first, of: SessionID("ours"), harness: .codex)
        _ = try write(second, Self.meta(second) + Self.prompt("m1", "Two"))
        try await indexer.scan()
        #expect(try store.session(SessionID("ours")) != nil)
        #expect(try store.session(SessionID(first)) == nil)
        #expect(try store.session(SessionID(second)) != nil)
    }

    @Test func aGoalsObjectiveIsTheTitle() async throws {
        let goal = Self.line("event_msg", #"{"type":"thread_goal_updated","threadId":"\#(Self.a)","goal":{"objective":"All tests pass","status":"active","createdAt":1}}"#)
        _ = try write(Self.a, Self.meta(Self.a) + goal)
        try await indexer.scan()
        #expect(try store.session(SessionID(Self.a))?.firstPrompt == "All tests pass")
        try await indexer.consumeDirty()
        #expect(try store.session(SessionID(Self.a))?.firstPrompt == "All tests pass")
    }

    @Test func titlesOfGoalsReadBeforeLoseTheCommand() throws {
        let db = try DatabaseQueue()
        try SessionIndexStore.migrator.migrate(db, upTo: "v28-accounts-per-harness")
        try db.write { db in
            for (id, prompt) in [("a", "/goal All tests pass"), ("b", "/goal"), ("c", "Say /goal x")] {
                try db.execute(sql: "INSERT INTO session (id, path, encodedFolder, size, inode, mtime, firstPrompt, relocated) VALUES (?, ?, 'f', 0, 0, ?, ?, 0)",
                               arguments: [id, id, Date(), prompt])
            }
        }
        try SessionIndexStore.migrator.migrate(db)
        #expect(try db.read { try String.fetchAll($0, sql: "SELECT firstPrompt FROM session ORDER BY id") } == ["All tests pass", "/goal", "Say /goal x"])
    }

    @Test func aNameGivenInCodexIsTheTitle() async throws {
        let url = try write(Self.a, Self.meta(Self.a) + Self.prompt("p", "Hi"))
        try await indexer.filesChanged([url])
        let names = home.appending(path: "session_index.jsonl")
        func named(_ id: String, _ name: String) -> String { #"{"id":"\#(id)","thread_name":"\#(name)"}"# }
        let lines: [String] = [named(Self.a, "First"), named(Self.a, "Second"), named(Self.b, "Early"), ""]
        try Data(lines.joined(separator: "\n").utf8).write(to: names)
        try await indexer.filesChanged([names])
        #expect(try store.session(SessionID(Self.a))?.displayName == "Second")
        // A Session indexed after it was named gets the name too.
        try write(Self.b, Self.meta(Self.b) + Self.prompt("q", "Other"))
        try await indexer.scan()
        #expect(try store.session(SessionID(Self.b))?.displayName == "Early")
    }

    /// Codex writes that the turn a fork was cut in was interrupted. Nobody stopped it; a stop in the fork's own turn is one.
    @Test func aForksCutIsNoStop() async throws {
        let abort = Self.line("event_msg", #"{"type":"turn_aborted","turn_id":"t","reason":"interrupted"}"#)
        let start = Self.meta(Self.a) + Self.prompt("p1", "One")
        try write(Self.a, start)
        let fork = try write(Self.b, Self.meta(Self.b, base(Self.a, start.utf8.count)) + abort + Self.line("turn_context", "{}") + Self.prompt("p2", "Two") + abort)
        var outline = TranscriptOutlineBuilder()
        try TranscriptFileReader(fileURL: fork).extendOutline(&outline)
        #expect(outline.rows.count == 3)
        if case .stopped? = outline.rows.last {} else { Issue.record("the fork's own stop is missing") }
    }

    @Test func aForkReadsItsParentsPartFirst() async throws {
        let start = Self.meta(Self.a) + Self.prompt("p1", "One")
        let parent = try write(Self.a, day: "25", start + Self.prompt("p2", "Two"))
        let fork = try write(Self.b, Self.meta(Self.b, base(Self.a, start.utf8.count), cwd: "/Users/test/other") + Self.prompt("p3", "Three"))
        let reader = TranscriptFileReader(fileURL: fork)
        let read = try reader.readMetadata()
        #expect(read.items.compactMap(\.promptText) == ["One", "Three"])
        #expect(read.newOffset == FileStat.of(fork)?.size)
        // Every offset leads back to its line.
        for m in read.items where m.promptText != nil {
            #expect(try reader.entry(at: m.offset)?.metadata?.promptText == m.promptText)
        }
        // From the middle of the fork's own part, and up to the parent's end.
        #expect(try reader.readMetadata(from: read.items.last!.offset).items.compactMap(\.promptText) == ["Three"])
        #expect(try reader.readMetadata(from: 0, upTo: ByteOffset(start.utf8.count)).items.compactMap(\.promptText) == ["One"])

        try await indexer.filesChanged([parent, fork])
        try await indexer.consumeDirty()
        let row = try #require(try store.session(SessionID(Self.b)))
        #expect(row.cwd == "/Users/test/other")
        #expect(row.rootUuid == "p1")
        #expect(try await indexer.scan().unchanged == 2)
        #expect(try store.forkOrigin(of: SessionID(Self.b))?.parent == SessionID(Self.a))
    }

    /// A side chat is known by its first message, and marked where its file goes on from the Session's (ADR 0074).
    @Test func aSideChatIsPlacedWhereItBranched() async throws {
        let start = Self.meta(Self.a) + Self.prompt("p1", "One"), more = Self.prompt("p2", "Two")
        let parent = try write(Self.a, start + more)
        let question = SideChatMarker.reminder.replacing("\n", with: "\\n") + "Why?"
        let side = try write(Self.b, Self.meta(Self.b, base(Self.a, start.utf8.count)) + Self.prompt("s1", question))
        try await indexer.filesChanged([parent, side])
        try await indexer.consumeDirty()
        let row = try #require(try store.session(SessionID(Self.b)))
        #expect(row.isSideChat && row.rootUuid == "p1")
        let place = try #require(row.sideChatBranchUuid)
        let offset = try #require(SideChatMarker.offsets(of: [place], in: parent)[place])
        let rows = try TranscriptFileReader(fileURL: parent).readMetadata().items
        #expect(rows.last { $0.offset <= offset }?.promptText == "One")
        #expect(SideChatMarker.openingOffset(in: side) == ByteOffset(start.utf8.count + Self.meta(Self.b, base(Self.a, start.utf8.count)).utf8.count))
        // A fork from before that point doesn't have it.
        let early = try write("01a2b230-7ef4-7850-9da6-1a09af872814", Self.meta("01a2b230-7ef4-7850-9da6-1a09af872814", base(Self.a, Self.meta(Self.a).utf8.count)))
        #expect(SideChatMarker.offsets(of: [place], in: early).isEmpty)
    }

    /// Its marker stays, where the rewind cut, so the side chat can still be opened (ADR 0059).
    @Test func aSideChatOfARewoundTurnIsPlacedAtTheCut() throws {
        let start = Self.meta(Self.a) + Self.prompt("p1", "One"), more = start + Self.prompt("p2", "Two")
        let old = try write(Self.a, more)
        let new = try write(Self.a, file: Self.a2, Self.meta(Self.a, base(Self.a, start.utf8.count)) + Self.prompt("p3", "Three"))
        let cut = ByteOffset(start.utf8.count - 1)
        let removed = "\(Self.a):\(more.utf8.count)"
        #expect(SideChatMarker.offsets(of: [removed], in: old)[removed] == ByteOffset(more.utf8.count - 1))
        #expect(SideChatMarker.offsets(of: [removed], in: new)[removed] == cut)
        // Rewound again to before that: a place in the file it left leads to the same cut.
        let last = "01a2b230-6e24-7391-aec2-3fd42553ac64", left = "\(Self.a2):400"
        let newest = try write(Self.a, file: last, Self.meta(Self.a, base(Self.a, start.utf8.count)))
        #expect(SideChatMarker.offsets(of: [left], in: newest)[left] == cut)
    }

    @Test func aRevertMovesTheSessionToItsNewFile() async throws {
        let start = Self.meta(Self.a) + Self.prompt("p1", "One")
        let old = try write(Self.a, start + Self.prompt("p2", "Dropped"))
        try await indexer.filesChanged([old], open: SessionID(Self.a))
        #expect(try store.searchPrompts("dropped").count == 1)
        let born = try store.session(SessionID(Self.a))?.bornAt

        let new = try write(Self.a, file: Self.a2, Self.meta(Self.a, base(Self.a, start.utf8.count)) + Self.prompt("p3", "Kept"))
        try await indexer.filesChanged([new], open: SessionID(Self.a))
        var row = try #require(try store.session(SessionID(Self.a)))
        #expect(row.path == new.path)
        #expect(row.firstPrompt == "One")
        #expect(row.bornAt == born)
        #expect(try store.searchPrompts("dropped").isEmpty)
        #expect(try store.searchPrompts("kept").count == 1)

        // The old file changes, or goes: the Session stays where it is.
        try Data((start + Self.prompt("p2", "Dropped") + Self.prompt("p4", "Late")).utf8).write(to: old)
        try await indexer.filesChanged([old])
        row = try #require(try store.session(SessionID(Self.a)))
        #expect(row.path == new.path)
        #expect(try store.sessions().count == 1)
        #expect(try await indexer.scan().removed == 0)
        #expect(try store.session(SessionID(Self.a))?.path == new.path)
    }

    /// The context's fill and window are the last count's, in a fork and after a revert the last one that's kept.
    @Test func theContextIsTheLastCounts() async throws {
        func count(_ tokens: Int, _ window: Int) -> String {
            Self.line("event_msg", #"{"type":"token_count","info":{"last_token_usage":{"input_tokens":0,"total_tokens":\#(tokens)},"model_context_window":\#(window)}}"#)
        }
        func context(_ id: String) async throws -> [Int?] {
            try await indexer.scan()
            try await indexer.consumeDirty()
            let r = try #require(try store.session(SessionID(id)))
            // Not Claude's usage: no Cache ring.
            #expect(r.lastResponseAt == nil && r.lastUsageJSON == nil)
            return [r.contextTokens, r.contextWindow]
        }
        let empty = Self.meta(Self.a) + Self.prompt("p1", "One")
        let old = try write(Self.a, empty)
        #expect(try await context(Self.a) == [nil, nil])
        let start = empty + count(12_461, 258_400)
        // Another model's window, then a review, which counts nothing.
        let all = start + Self.prompt("p2", "Two") + count(16_801, 475_000)
            + Self.line("event_msg", #"{"type":"task_started","turn_id":"inner","model_context_window":100000}"#)
        let handle = try FileHandle(forWritingTo: old)
        try handle.write(contentsOf: Data(all.utf8))
        try handle.close()
        #expect(try await context(Self.a) == [16_801, 475_000])
        try write(Self.b, Self.meta(Self.b, base(Self.a, start.utf8.count)))
        #expect(try await context(Self.b) == [12_461, 258_400])
        try write(Self.a, file: Self.a2, Self.meta(Self.a, base(Self.a, start.utf8.count)))
        #expect(try await context(Self.a) == [12_461, 258_400])
        try write(Self.a, file: "01a2b230-6e24-7391-aec2-3fd42553ac64", Self.meta(Self.a, base(Self.a, empty.utf8.count)))
        #expect(try await context(Self.a) == [nil, nil])
    }

    @Test func theFirstPromptBecomesTheTitleWhenItsLineLands() async throws {
        let start = Self.meta(Self.a)
        let url = try write(Self.a, start)
        try await indexer.filesChanged([url])
        #expect(try store.session(SessionID(Self.a))?.displayName == "New Session")
        try Data((start + Self.prompt("p", "Fix it")).utf8).write(to: url)
        try await indexer.filesChanged([url])
        #expect(try store.session(SessionID(Self.a))?.displayName == "Fix it")
    }

    @Test func aFileWithoutItsFirstLineWaits() async throws {
        let line = Self.meta(Self.a, #""source":"exec""#)
        let url = try write(Self.a, String(line.dropLast(20)))
        try await indexer.filesChanged([url])
        #expect(try store.sessions().isEmpty)
        try Data(line.utf8).write(to: url)
        try await indexer.filesChanged([url])
        #expect(try store.session(SessionID(Self.a))?.isRun == true)
    }

    /// Codex keeps its file open, and FSEvents reports a write only when a file is closed.
    @Test func anOpenThreadsWritesAreSeenWhileItsFileStaysOpen() async throws {
        let url = try write(Self.a, Self.meta(Self.a))
        let locks = home.appending(path: "thread-writer-locks")
        try FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true)
        try Data().write(to: locks.appending(path: Self.a + ".lock"))
        let (changes, continuation) = AsyncStream.makeStream(of: [URL].self)
        let watcher = CodexWatcher(home: home, latency: 0.05) { continuation.yield($0) }
        watcher.start()
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        // Until one is reported after its write; the first reports can be about the file as it was.
        let writes = Task {
            for i in 0..<100 {
                try await Task.sleep(for: .milliseconds(100))
                try handle.write(contentsOf: Data(Self.prompt("p\(i)", "More").utf8))
            }
            continuation.finish()
        }
        var reports = 0
        for await urls in changes where urls.contains(url) {
            reports += 1
            if reports == 4 { break }
        }
        writes.cancel()
        #expect(reports == 4)
        withExtendedLifetime(watcher) {}
    }

    // MARK: Working threads (ADR 0231)

    static let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    static func event(_ payload: String, at date: Date = Date()) -> String {
        #"{"timestamp":"\#(date.formatted(stamp))","type":"event_msg","payload":\#(payload)}"# + "\n"
    }
    static func started(_ turn: String, at date: Date = Date()) -> String { event(#"{"type":"task_started","turn_id":"\#(turn)"}"#, at: date) }
    static func ended(_ turn: String, _ type: String = "task_complete") -> String { event(#"{"type":"\#(type)","turn_id":"\#(turn)"}"#) }
    static func item(_ type: String, _ turn: String) -> String { event(#"{"type":"item_completed","turn_id":"\#(turn)","item":{"type":"\#(type)","id":"i"}}"#) }

    /// The latest start or end decides, read back from the end of a long file, and then from what's added.
    @Test func theLastTurnIsOpenOrEnded() throws {
        func open(_ text: String) throws -> Bool {
            let url = try write(Self.a, Self.meta(Self.a) + text)
            var tail = CodexTurnTail()
            tail.read(url)
            return tail.openSince != nil
        }
        #expect(try !open(""))
        #expect(try open(Self.started("1")))
        #expect(try !open(Self.started("1") + Self.ended("1")))
        #expect(try !open(Self.started("1") + Self.ended("1", "turn_aborted")))
        // A command that outlived its turn, and a text that names an event.
        #expect(try !open(Self.started("1") + Self.ended("1") + Self.item("CommandExecution", "1")))
        #expect(try !open(Self.started("1") + Self.ended("1") + Self.prompt("p", #"grep \"task_started\""#)))
        // A review: its reviewer's turn never gets an end.
        let review = Self.item("EnteredReviewMode", "r") + Self.started("inner")
        #expect(try open(Self.item("EnteredReviewMode", "r")))
        #expect(try open(review))
        #expect(try !open(review + Self.item("ExitedReviewMode", "r") + Self.ended("r")))
        // Lines longer than what's read at once, before and after the start.
        let long = Self.line("response_item", #"{"text":"\#(String(repeating: "x", count: 700_000))"}"#)
        #expect(try open(long + Self.started("1") + long + long))
        #expect(try !open(long + long))

        let url = try write(Self.a, Self.meta(Self.a) + Self.started("1") + String(Self.ended("1").dropLast(5)))
        var tail = CodexTurnTail()
        tail.read(url)
        #expect(tail.openSince != nil)  // its end is still being written
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(Self.ended("1").suffix(5).utf8))
        tail.read(url)
        #expect(tail.openSince == nil)
        try handle.write(contentsOf: Data(Self.started("2").utf8))
        tail.read(url)
        #expect(tail.openSince != nil)
    }

    /// A thread another process has, and what the watcher says of it.
    private final class Elsewhere {
        let thread: String, url: URL, lock: URL, file: FileHandle, process = Process()
        let watcher: CodexWatcher
        private var reports: AsyncStream<Set<String>>.Iterator

        /// `text` is made once the lock is there: a turn stamped earlier would be older than its lock, and so a dead process's.
        init(_ test: CodexIndexTests, _ thread: String, meta: String? = nil, _ text: @autoclosure () -> String, settle: TimeInterval = 0.05) throws {
            self.thread = thread
            url = try test.write(thread, (meta ?? CodexIndexTests.meta(thread)))
            let locks = test.home.appending(path: "thread-writer-locks")
            try FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true)
            lock = locks.appending(path: thread + ".lock")
            try Data().write(to: lock)
            file = try FileHandle(forWritingTo: url)
            try file.seekToEnd()
            process.executableURL = URL(fileURLWithPath: "/bin/sleep")
            process.arguments = ["60"]
            try process.run()
            try file.write(contentsOf: Data(text().utf8))
            let (stream, continuation) = AsyncStream.makeStream(of: Set<String>.self)
            reports = stream.makeAsyncIterator()
            let pid = process.processIdentifier
            watcher = CodexWatcher(home: test.home, latency: 0.05, settle: settle, holders: { _ in kill(pid, 0) == 0 ? [pid] : [] },
                                   working: { continuation.yield($0) }) { _ in }
            watcher.start()
        }
        deinit { process.terminate(); try? file.close() }

        func add(_ text: String) throws { try file.write(contentsOf: Data(text.utf8)) }
        func next() async -> Bool? { await reports.next()?.contains(thread) }
    }

    @Test(.timeLimit(.minutes(1))) func aThreadWorksFromItsTurnsStartToItsEnd() async throws {
        let it = try Elsewhere(self, Self.a, Self.started("1") + Self.ended("1"))
        #expect(await it.next() == false)
        try it.add(Self.started("2"))
        #expect(await it.next() == true)
        try it.add(Self.item("AgentMessage", "2") + Self.ended("2"))
        #expect(await it.next() == false)
        // A command that outlived the turn isn't work: the next report is the next turn's.
        try it.add(Self.item("CommandExecution", "2"))
        try await Task.sleep(for: .milliseconds(300))
        try it.add(Self.started("3"))
        #expect(await it.next() == true)
        // Codex quit: its lock is gone.
        try FileManager.default.removeItem(at: it.lock)
        #expect(await it.next() == false)
    }

    /// A goal's next turn starts right after the last one's end: one stretch of work.
    @Test(.timeLimit(.minutes(1))) func aGoalsTurnsAreOneStretch() async throws {
        let it = try Elsewhere(self, Self.a, Self.started("1"), settle: 0.6)
        #expect(await it.next() == true)
        for turn in 1...4 {
            try it.add(Self.ended("\(turn)"))
            try await Task.sleep(for: .milliseconds(200))  // reported apart
            try it.add(Self.started("\(turn + 1)"))
            try await Task.sleep(for: .milliseconds(200))
        }
        let end = Date()
        try it.add(Self.ended("5"))
        #expect(await it.next() == false)
        #expect(Date().timeIntervalSince(end) > 0.5)  // not from a gap between two turns
    }

    /// A crash writes nothing and leaves the lock file. Reopening the thread makes a new one, also when the process is older than the turn.
    @Test(.timeLimit(.minutes(1))) func aCrashedTurnIsOver() async throws {
        let it = try Elsewhere(self, Self.a, Self.started("1"))
        #expect(await it.next() == true)
        try await Task.sleep(for: .seconds(1))  // the events of the files made above come first
        kill(it.process.processIdentifier, SIGKILL)
        #expect(await it.next() == false)
    }

    @Test(.timeLimit(.minutes(1))) func aTurnOlderThanItsLockIsDead() async throws {
        let it = try Elsewhere(self, Self.a, Self.started("1", at: Date() - 60))
        #expect(await it.next() == false)
        try it.add(Self.started("2"))
        #expect(await it.next() == true)
        // Reopened while the app watches.
        try FileManager.default.removeItem(at: it.lock)
        try Data().write(to: it.lock)
        #expect(await it.next() == false)
    }

    @Test(.timeLimit(.minutes(1))) func anAutomatedThreadIsNoWork() async throws {
        let it = try Elsewhere(self, Self.a, meta: Self.meta(Self.a, #""source":"exec""#), Self.started("1"))
        #expect(await it.next() == false)
    }

    /// Each Account has a folder of its own (ADR 0228). One made by copying another has its threads too: they stay the first one's.
    @Test func everyAccountsFolderIsReadAndACopyDoesntTakeSessions() async throws {
        let first = try write(Self.a, Self.meta(Self.a) + Self.prompt("p", "Fix it"))
        let other = FileManager.default.temporaryDirectory.appending(path: "codex-home-\(UUID().uuidString)").resolvingSymlinksInPath()
        let day = other.appending(path: "sessions/2026/12/26")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let copy = day.appending(path: first.lastPathComponent)
        try FileManager.default.copyItem(at: first, to: copy)
        let own = day.appending(path: "rollout-2026-12-26T11-00-00-\(Self.b).jsonl")
        try Data((Self.meta(Self.b) + Self.prompt("q", "Theirs")).utf8).write(to: own)

        await indexer.setSources([CodexHome(home), CodexHome(other)])
        try await indexer.scan()
        #expect(try store.session(SessionID(Self.a))?.path == first.path && store.session(SessionID(Self.b))?.path == own.path)
        try await indexer.filesChanged([copy])
        #expect(try store.session(SessionID(Self.a))?.path == first.path)
        await indexer.setSources([CodexHome(home)])
        try await indexer.scan()
        #expect(try store.session(SessionID(Self.b)) == nil)
    }
}
