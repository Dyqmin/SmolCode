import AppCore
import Darwin
import Foundation
import GRDB
import ReadModel
import Synchronization

/// `stat` of one transcript: what change and rewrite detection compare.
public struct FileStat: Sendable, Equatable {
    public var inode: UInt64
    public var size: UInt64
    public var mtime: Date
    /// When the file was created. A fork's file is always younger than its parent's (ADR 0039).
    public var birthtime: Date? = nil

    public static func of(_ url: URL) -> FileStat? {
        var st = Darwin.stat()
        guard stat(url.path, &st) == 0 else { return nil }
        // Millisecond precision: what SQLite keeps, so a stored mtime compares equal to a fresh stat.
        let ms = Int64(st.st_mtimespec.tv_sec) * 1000 + Int64(st.st_mtimespec.tv_nsec) / 1_000_000
        let mtime = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let birth = Date(timeIntervalSince1970: TimeInterval(st.st_birthtimespec.tv_sec)
                         + TimeInterval(st.st_birthtimespec.tv_nsec / 1_000_000) / 1000)
        // A Codex file that goes on from another one counts from that one's start, like its reader's offsets.
        let before = TranscriptFormat.of(url) == .codex ? CodexRollout.inheritedLength(of: url) : 0
        return FileStat(inode: UInt64(st.st_ino), size: before + UInt64(st.st_size), mtime: mtime, birthtime: birth)
    }
}

extension TranscriptFileState {
    /// A rewritten file (new inode, or shorter than what was read) must be rescanned from 0.
    public func needsRescan(current: FileStat) -> Bool {
        current.inode != inode || current.size < readOffset
    }
}

/// What a scan or update did. Tests use it to prove that a warm launch only stats files.
public struct IndexStats: Sendable, Equatable {
    public var statted = 0
    public var added = 0
    public var markedDirty = 0
    public var rescanned = 0
    public var removed = 0
    public var consumed = 0
    public var unchanged: Int { statted - added - markedDirty - rescanned }
}

/// Keeps the index in step with the transcripts of every Account of every harness (ADRs 0109, 0213, 0228), a `TranscriptSource` each. Reads them
/// read-only; never writes there.
///
/// - `scan()` stats every transcript. New files get a quick head + tail pass (sidebar-ready); changed files
///   are marked dirty; rewritten files are reset. Unchanged files are not opened.
/// - `consume(_:)` reads a Session's new bytes `[readOffset, size)` at the metadata level: prompts into
///   FTS5, titles, activity, usage, unsupported rows. Called when a Session opens, and on idle for the rest.
public actor SessionIndexer {
    public nonisolated let store: SessionIndexStore
    /// The folders read. Of two files of one conversation the first folder's counts.
    private var sources: [any TranscriptSource]
    /// Rows seen dirty and not consumed since: a change to one needs no database read (a Session streaming
    /// elsewhere changes its file many times a second), unless the file was rewritten.
    private var dirtyRows: [String: TranscriptFileState] = [:]
    /// A harness's own ID for a conversation (ADR 0235).
    private struct Thread: Hashable { var harness: Harness, id: String }
    /// Sessions of ours by thread, as far as they were asked for.
    private var threadSessions: [Thread: String] = [:]
    /// The names given in the harnesses, and the state of their files when they were read.
    private var threadNames: [Thread: String] = [:]
    private var threadNamesStats: [URL: FileStat] = [:]

    /// It reads files now: a call would wait until it's done.
    public nonisolated var isBusy: Bool { busy.load(ordering: .relaxed) }
    private nonisolated let busy = Atomic(false)

    public init(store: SessionIndexStore, sources: [any TranscriptSource]) {
        self.store = store
        self.sources = Self.distinct(sources)
    }

    /// Changes the folders read (an Account was added or removed). The next `scan()` adds and drops Sessions.
    public func setSources(_ sources: [any TranscriptSource]) { self.sources = Self.distinct(sources) }

    /// Two Accounts may name one folder by different paths.
    private static func distinct(_ sources: [any TranscriptSource]) -> [any TranscriptSource] {
        var seen = Set<String>()
        return sources.filter { seen.insert($0.folder.path).inserted }
    }

    private func source(of url: URL) -> (any TranscriptSource)? { sources.first { $0.holds(url) } }

    /// The Session a transcript belongs to: its file name, or for a harness that picks its own IDs the Session started here that has the file's
    /// thread, else the thread's own ID.
    private func sessionID(_ url: URL, in source: any TranscriptSource) throws -> String {
        guard let id = source.threadID(of: url) else { return url.deletingPathExtension().lastPathComponent }
        let thread = Thread(harness: source.harness, id: id)
        if let known = threadSessions[thread] { return known }
        let session = try store.db.read {
            try String.fetchOne($0, sql: "SELECT sessionId FROM harness_thread WHERE harness = ? AND threadId = ?", arguments: [thread.harness, id])
        }
        if let session { threadSessions[thread] = session }
        return session ?? id
    }

    private func transcripts() -> [(url: URL, source: any TranscriptSource)] {
        var seen = Set<Thread>()
        return sources.flatMap { source in
            source.files().filter { url in source.threadID(of: url).map { seen.insert(Thread(harness: source.harness, id: $0)).inserted } ?? true }
                .map { ($0, source) }
        }
    }

    /// A folder that was copied has the other's threads too: a Session stays with the first folder that has it.
    private func isShadowed(_ url: URL, by known: SessionRecord) -> Bool {
        guard let mine = sources.firstIndex(where: { $0.holds(url) }), let its = sources.firstIndex(where: { $0.holds(known.url) }) else { return false }
        return its < mine && FileStat.of(known.url) != nil
    }

    /// Database work collected while reading files, flushed in batches. One transaction per batch keeps
    /// observers (the sidebar) from refetching once per file during a cold index.
    private typealias Write = @Sendable (Database) throws -> Void
    private static let batchSize = 64

    private func flush(_ writes: inout [Write]) throws {
        guard !writes.isEmpty else { return }
        let batch = writes
        writes.removeAll(keepingCapacity: true)
        try store.db.write { db in for w in batch { try w(db) } }
    }

    @discardableResult
    public func scan() throws -> IndexStats {
        busy.store(true, ordering: .relaxed)
        defer { busy.store(false, ordering: .relaxed) }
        var stats = IndexStats()
        let transcripts = transcripts()
        let known = try store.db.read { db in
            try SessionRecord.fetchAll(db).reduce(into: [String: SessionRecord]()) { $0[$1.id] = $1 }
        }
        var seen = Set<String>()
        var writes: [Write] = []
        readThreadNames(&writes)
        for (url, source) in transcripts {
            let id = try sessionID(url, in: source)
            seen.insert(id)
            try autoreleasepool { try update(url, in: source, known: known[id], stats: &stats, writes: &writes) }
            if writes.count >= Self.batchSize { try flush(&writes) }
        }
        let gone = known.keys.filter { !seen.contains($0) }
        for id in gone {
            dirtyRows[id] = nil
            writes.append { db in _ = try SessionRecord.deleteOne(db, key: id) }
        }
        stats.removed = gone.count
        try flush(&writes)
        return stats
    }

    /// Handles changed paths from the file watcher: stats them and marks them dirty (or adds/removes them). The
    /// `open` Session's new bytes are read at once instead.
    @discardableResult
    public func filesChanged(_ urls: [URL], open: SessionID? = nil) throws -> IndexStats {
        busy.store(true, ordering: .relaxed)
        defer { busy.store(false, ordering: .relaxed) }
        var stats = IndexStats()
        var writes: [Write] = []
        readThreadNames(&writes)
        for raw in urls where raw.pathExtension == "jsonl" {
            let url = raw.resolvingSymlinksInPath()
            // Subagents' transcripts sit in there too, and aren't Sessions.
            guard let source = source(of: url) else { continue }
            let id = try sessionID(url, in: source)
            let isOpen = id == open?.rawValue
            let st = FileStat.of(url)
            if !isOpen, let st, let state = dirtyRows[id], !state.needsRescan(current: st) { continue }
            let known = try store.db.read { try SessionIndexStore.session($0, id: id) }
            if st == nil {
                // An earlier file of the conversation: the Session is in a later one.
                if let known, known.threadId != nil, known.path != url.path { continue }
                dirtyRows[id] = nil
                if known != nil {
                    writes.append { db in _ = try SessionRecord.deleteOne(db, key: id) }
                    stats.removed += 1
                }
                continue
            }
            try update(url, in: source, known: known, consume: isOpen, stats: &stats, writes: &writes)
        }
        try flush(&writes)
        return stats
    }

    /// Consumes the new bytes of one Session. Returns the updated record.
    @discardableResult
    public func consume(_ id: SessionID) throws -> SessionRecord? {
        busy.store(true, ordering: .relaxed)
        defer { busy.store(false, ordering: .relaxed) }
        guard let record = try store.session(id) else { return nil }
        var writes: [Write] = []
        let finished = try autoreleasepool { try prepareConsume(record, writes: &writes) }
        try flush(&writes)
        return finished
    }

    /// On a first open the index and the table need the same lines. Feed both in file order.
    /// If idle indexing got there first, the caller builds the outline independently.
    public func consumeForDisplay(_ id: SessionID, fileURL: URL, outline: TranscriptOutlineBuilder) throws -> TranscriptOutlineBuilder? {
        busy.store(true, ordering: .relaxed)
        defer { busy.store(false, ordering: .relaxed) }
        guard let record = try store.session(id), record.url.path == fileURL.path else { return nil }
        var writes: [Write] = []
        var display: TranscriptOutlineBuilder? = outline
        _ = try prepareConsume(record, writes: &writes, display: &display)
        try flush(&writes)
        return display
    }

    /// The idle metadata pass: consumes every dirty Session, most recently modified first, in batches.
    @discardableResult
    public func consumeDirty(limit: Int = .max) throws -> Int {
        busy.store(true, ordering: .relaxed)
        defer { busy.store(false, ordering: .relaxed) }
        let records = try store.db.read { db in
            // Also rows whose pull requests lag (read before ADR 0177): caught up without re-reading the rest.
            try SessionRecord.fetchAll(db, sql: "SELECT * FROM session WHERE dirty OR prOffset < readOffset ORDER BY mtime DESC LIMIT ?",
                                       arguments: [limit])
        }
        var writes: [Write] = []
        var bytesInBatch: Int64 = 0
        for record in records {
            _ = try autoreleasepool { try prepareConsume(record, writes: &writes) }
            bytesInBatch += record.size - record.readOffset
            // Flush by count or by bytes read, so a run of big files still commits regularly.
            if writes.count >= Self.batchSize || bytesInBatch > 64 << 20 {
                try flush(&writes)
                bytesInBatch = 0
            }
        }
        try flush(&writes)
        return records.count
    }

    // MARK: - Internals

    private func prepareConsume(_ stored: SessionRecord, writes: inout [Write]) throws -> SessionRecord {
        var display: TranscriptOutlineBuilder?
        return try prepareConsume(stored, writes: &writes, display: &display)
    }

    private func prepareConsume(_ stored: SessionRecord, writes: inout [Write],
                                display: inout TranscriptOutlineBuilder?) throws -> SessionRecord {
        var record = stored
        guard let current = FileStat.of(record.url), let source = source(of: record.url) else { display = nil; return record }
        if record.fileState.needsRescan(current: current) {
            record = try prepareReset(record, url: record.url, in: source, stat: current, writes: &writes)
        }
        let base = record  // the row as written before this read
        let reader = TranscriptFileReader(fileURL: record.url)
        // Pull requests and branches read before ADR 0177 start further back; everything else from `readOffset`.
        let readFrom = record.readOffset
        let start = ByteOffset(min(record.prOffset, readFrom))
        if display?.readOffset != start { display = nil }
        var unsupported: [UnsupportedEntryRecord] = []
        var prompts: [PromptRecord] = []
        var links: [SessionPullRequestRecord] = []
        var branches = record.branchList
        let end = try reader.forEachMetadata(from: start, { m in
            display?.append(m)
            Self.collectPullRequests(m, of: record.threadId ?? record.id, session: record.id, links: &links, branches: &branches)
            guard Int64(m.offset) >= readFrom else { return }
            Self.apply(m, to: &record)
            // A prompt of images only has no text to search or recall.
            if m.isRealPrompt, let text = m.promptText, !text.isEmpty {
                // A quoted prompt's message, without the quote (ADR 0110) or code comments (ADR 0114), like its
                // title.
                prompts.append(PromptRecord(sessionId: record.id, uuid: m.uuid, timestamp: m.timestamp, cwd: m.cwd ?? record.cwd,
                                            text: Self.message(of: text)))
            }
        }, unsupported: { line in
            display?.appendUnsupported(line)
            unsupported.append(UnsupportedEntryRecord(sessionId: base.id, offset: Int64(line.offset), type: line.type))
        })
        display?.readOffset = end
        placeSideChat(&record, source)
        record.readOffset = Int64(end)
        record.prOffset = record.readOffset
        if !branches.isEmpty { record.branches = branches.joined(separator: "\n") }
        if record.bornAt == nil { record.bornAt = current.birthtime }
        record.size = Int64(current.size)
        record.mtime = current.mtime
        record.inode = Int64(current.inode)
        record.dirty = false  // a trailing partial line completes with another write, which marks it dirty again
        dirtyRows[record.id] = nil
        let finished = record
        let newPrompts = prompts
        let newLinks = links
        writes.append { [unsupported] db in
            // Only the changed columns: an observation whose columns didn't change (the sidebar doesn't read the
            // offsets) isn't run again.
            try finished.updateChanges(db, from: base)
            for p in newPrompts { try p.insert(db) }
            for u in unsupported { try u.upsert(db) }
            for l in newLinks {
                // A PR first found by its branch is the Session's own once a `pr-link` names it.
                try db.execute(sql: """
                    INSERT INTO session_pr (sessionId, url, repository, number, source, seenAt) VALUES (?, ?, ?, ?, 'link', ?)
                    ON CONFLICT(sessionId, url) DO UPDATE SET source = 'link'
                    """, arguments: [l.sessionId, l.url, l.repository, l.number, l.seenAt])
            }
        }
        return finished
    }

    /// A Session's own `pr-link` lines and the branches its own lines were on (ADR 0177). A fork's copy of its
    /// parent's lines keeps the parent's `sessionId` (cli-facts, "Forks"): those are the parent's PRs. `id` is the
    /// Session's ID in the file.
    static func collectPullRequests(_ m: EntryMetadata, of id: String, session: String? = nil, links: inout [SessionPullRequestRecord],
                                    branches: inout [String]) {
        guard m.sessionID == nil || m.sessionID == id else { return }
        if let pr = m.pullRequest, !links.contains(where: { $0.url == pr.url }) {
            links.append(SessionPullRequestRecord(sessionId: session ?? id, url: pr.url, repository: pr.repository, number: pr.number,
                                                  source: "link", seenAt: m.timestamp))
        }
        if let branch = m.gitBranch, !branch.isEmpty, branch != "HEAD", !branches.contains(branch) {
            branches.append(branch)
        }
    }

    private func update(_ url: URL, in source: any TranscriptSource, known: SessionRecord?, consume: Bool = false, stats: inout IndexStats,
                        writes: inout [Write]) throws {
        guard let st = FileStat.of(url) else { return }
        let thread = source.threadID(of: url)
        // Until its file says whether it's a Session of the user's, there's none.
        if known?.path != url.path, thread != nil, source.look(at: url) == nil { return }
        stats.statted += 1
        guard var record = known else {
            let fresh = try quickIndex(url, in: source, id: try sessionID(url, in: source), stat: st)
            if let thread { dirtyRows[thread] = nil }
            writes.append { db in
                var fresh = fresh
                // A new thread's file can be read before the app has stored whose it is (`noteThread`): that row has the thread's ID.
                if let thread, thread != fresh.id, let early = try SessionIndexStore.session(db, id: thread), early.harness == fresh.harness {
                    fresh.lastSeenOffset = min(early.lastSeenOffset, fresh.size)
                    try early.delete(db)
                }
                try fresh.insert(db)
            }
            stats.added += 1
            if consume, (try? prepareConsume(fresh, writes: &writes)) != nil { stats.consumed += 1 }
            return
        }
        if thread != nil, record.path != url.path {
            guard !isShadowed(url, by: record) else { return }
            // A revert goes on in a new file. A late change to the old one is nothing to the Session.
            guard source.isLater(url, than: record.url) || FileStat.of(record.url) == nil else { return }
            let moved = try prepareReset(record, url: url, in: source, stat: st, writes: &writes)
            stats.rescanned += 1
            if consume, (try? prepareConsume(moved, writes: &writes)) != nil { stats.consumed += 1 }
            return
        }
        // One with a thread may be there before the prompt is in it, so the quick pass found none: read on until there is one, its title.
        let consume = consume || thread != nil && record.firstPrompt == nil
        let changed = UInt64(record.size) != st.size || abs(record.mtime.timeIntervalSince(st.mtime)) >= 0.001
        if consume, changed || record.dirty {
            // One write, not marking it dirty and reading it right after (each write re-runs every observation). A
            // rewrite is reset there; a failed read leaves the row for the next change, not the whole batch unwritten.
            if (try? prepareConsume(record, writes: &writes)) != nil { stats.consumed += 1 }
        } else if record.fileState.needsRescan(current: st) {
            _ = try prepareReset(record, url: url, in: source, stat: st, writes: &writes)
            stats.rescanned += 1
        } else if record.dirty {
            // Left alone: its consume reads to the file's end anyway, and every write here re-runs each observation
            // of the index.
            dirtyRows[record.id] = record.fileState
        } else if changed {
            let base = record
            record.size = Int64(st.size)
            record.mtime = st.mtime
            record.dirty = true
            let changed = record
            writes.append { try changed.updateChanges($0, from: base) }
            stats.markedDirty += 1
        }
    }

    /// A rewritten file: offsets go back to 0 (lastSeenOffset clamped), derived rows are dropped, and the
    /// quick pass runs again. Workspace assignment and lastSeenOffset survive.
    private func prepareReset(_ old: SessionRecord, url: URL, in source: any TranscriptSource, stat: FileStat, writes: inout [Write]) throws -> SessionRecord {
        dirtyRows[old.id] = nil
        var record = try quickIndex(url, in: source, id: old.id, stat: stat)
        record.lastSeenOffset = min(old.lastSeenOffset, Int64(stat.size))
        let fresh = record
        let id = old.id
        writes.append { db in
            try PromptRecord.filter(Column("sessionId") == id).deleteAll(db)
            try UnsupportedEntryRecord.filter(Column("sessionId") == id).deleteAll(db)
            try SessionPullRequestRecord.filter(Column("sessionId") == id && Column("source") == "link").deleteAll(db)
            try fresh.update(db)
        }
        return fresh
    }

    /// Head (up to the first real prompt) plus a bounded tail read. Leaves readOffset at 0 and the row dirty,
    /// so the full metadata pass still runs later for FTS5.
    private func quickIndex(_ url: URL, in source: any TranscriptSource, id: String, stat: FileStat) throws -> SessionRecord {
        var record = SessionRecord(
            id: id, path: url.path,
            encodedFolder: url.deletingLastPathComponent().lastPathComponent,
            size: Int64(stat.size), inode: Int64(stat.inode), mtime: stat.mtime,
            readOffset: 0, lastSeenOffset: 0, dirty: true, relocated: false)
        record.bornAt = stat.birthtime
        let look = source.look(at: url)
        // First, so a fork is where its own file says, not where its parent's does.
        if let look { record.cwd = look.cwd; RunClassifier.apply(to: &record) }
        let reader = TranscriptFileReader(fileURL: url)
        for m in try reader.readHead().items { Self.apply(m, to: &record) }
        for m in try reader.readTail().items { Self.apply(m, to: &record) }
        record.harness = source.harness
        if let thread = source.threadID(of: url) {
            record.threadId = thread
            if let name = threadNames[Thread(harness: source.harness, id: thread)] { (record.title, record.titleSource) = (name, TitleSource.custom.rawValue) }
        }
        if let look {
            record.gitBranch = look.branch
            record.bornAt = look.bornAt ?? stat.birthtime
            if look.isAutomated { (record.isRun, record.runParentId) = (true, look.parentThreadID) }
        }
        placeSideChat(&record, source)
        return record
    }

    /// A side chat branched where its file goes on from another one (ADR 0074). Other harnesses' lines say where.
    private func placeSideChat(_ record: inout SessionRecord, _ source: any TranscriptSource) {
        guard record.isSideChat, record.sideChatBranchUuid == nil else { return }
        record.sideChatBranchUuid = source.look(at: record.url)?.branchPoint
    }

    /// The names are in files of their own, and are read again when one changed.
    private func readThreadNames(_ writes: inout [Write]) {
        let stats = sources.compactMap(\.names).reduce(into: [URL: FileStat]()) { $0[$1] = FileStat.of($1) }
        guard stats != threadNamesStats else { return }
        threadNamesStats = stats
        var names: [Thread: String] = [:]
        for source in sources.reversed() {  // the first folder's win
            for (id, name) in source.readNames() { names[Thread(harness: source.harness, id: id)] = name }
        }
        let changed = names.filter { threadNames[$0.key] != $0.value }
        threadNames = names
        guard !changed.isEmpty else { return }
        writes.append { db in
            for (thread, name) in changed {
                try db.execute(sql: "UPDATE session SET title = ?, titleSource = ? WHERE harness = ? AND threadId = ? AND title IS NOT ?",
                               arguments: [name, TitleSource.custom.rawValue, thread.harness, thread.id, name])
            }
        }
    }

    /// Folds one metadata entry into a Session row. Order matters: later entries win.
    /// A prompt's message without the quotes and code comments in front (ADRs 0110, 0114).
    static func message(of text: String) -> String {
        let message = PromptComments.body(of: PromptQuotes.body(of: text))
        return NestedBrief(message)?.task ?? message  // a nested Session's task, not its background (ADR 0205)
    }

    /// A Session that starts with a goal is named by what it's for, without the command.
    private static func titleText(_ message: String) -> String {
        let command = "/goal "
        guard message.hasPrefix(command) else { return message }
        let objective = message.dropFirst(command.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return objective.isEmpty ? message : objective
    }

    static func apply(_ m: EntryMetadata, to r: inout SessionRecord) {
        if r.cwd == nil, let cwd = m.cwd { r.cwd = cwd; RunClassifier.apply(to: &r) }
        // A fork starts with a copy of its parent's lines, uuids included: the first user line's uuid is
        // shared by the whole family (ADR 0039).
        if r.rootUuid == nil, m.type == "user", let uuid = m.uuid { r.rootUuid = uuid }
        if let moved = m.relocatedCwd { r.cwd = moved; r.relocated = true; RunClassifier.apply(to: &r) }
        if let ts = m.timestamp {
            if r.createdAt == nil || ts < r.createdAt! { r.createdAt = ts }
            if r.lastActivityAt == nil || ts > r.lastActivityAt! { r.lastActivityAt = ts }
        }
        if m.isRealPrompt, r.firstPrompt == nil, m.promptText?.isEmpty == false {
            r.firstPrompt = m.promptText.map { Self.titleText(Self.message(of: $0)) }
            if let branch = m.gitBranch { r.gitBranch = branch }
        }
        if let title = m.title {
            r.title = title.text
            r.titleSource = title.source.rawValue
            // The desktop app titles a side chat "Side chat" as soon as it's opened (cli-facts).
            if title.source == .custom, title.text == "Side chat" { r.isSideChat = true }
        }
        if m.opensSideChat, r.sideChatBranchUuid == nil {
            r.isSideChat = true
            r.sideChatBranchUuid = m.parentUuid
        }
        if let last = m.lastPrompt { r.lastPrompt = last }
        // A next step belongs to the turn it ends: a new prompt starts the next turn (ADR 0144).
        if !m.isSidechain {
            if m.isRealPrompt { r.nextStepRecap = nil; r.nextStepBlocked = false }
            if m.type == "assistant", let step = m.nextStep { r.nextStepRecap = step.recap; r.nextStepBlocked = step.blocked }
        }
        if !m.isSidechain, let mode = m.permissionMode { r.permissionMode = mode }
        if let fill = m.contextFill { (r.contextTokens, r.contextWindow) = (fill.tokens, fill.window) }
        if m.type == "codex:turn_context" {  // Codex's, one per turn
            if let model = m.model { r.model = model }
            if let effort = m.effort { r.effort = effort }
        }
        if let e = m.entrypoint {
            r.entrypoint = e
            var seen = Set((r.entrypointsSeen ?? "").split(separator: ",").map(String.init))
            if seen.insert(e).inserted { r.entrypointsSeen = seen.sorted().joined(separator: ",") }
        }
        // Main thread only: a subagent's calls have their own context. `<synthetic>` lines (API errors the
        // CLI writes itself) carry zero usage and would empty the context meter.
        if m.type == "assistant", !m.isSidechain, m.model != "<synthetic>" {
            if let model = m.model { r.model = model }
            if let effort = m.effort { r.effort = effort }
            if let usage = m.usage, ContextUsage.tokens(of: usage) > 0 {
                if let ts = m.timestamp { r.lastResponseAt = ts }
                r.lastUsageJSON = (try? JSONEncoder().encode(usage)).flatMap { String(data: $0, encoding: .utf8) }
                if let ttl = usage.cacheWriteTTL {
                    r.cacheTTL = ttl.rawValue
                    r.lastCacheWriteAt = m.timestamp ?? r.lastCacheWriteAt
                }
            }
        }
    }
}
