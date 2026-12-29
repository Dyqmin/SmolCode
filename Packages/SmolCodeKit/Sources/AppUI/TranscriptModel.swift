import AppCore
import Darwin
import Foundation
import ReadModel
import SessionIndex

/// The open transcript: an outline of rows from metadata (cheap, kept for the whole file) and decoded
/// content for visible rows only (the last 200 decoded). Grows in place as the JSONL grows.
@MainActor @Observable
final class TranscriptModel {
    let sessionID: SessionID
    let fileURL: URL
    private(set) var rows: [TranscriptRow] = []
    /// Bumped on every outline change; the table view reloads on it.
    private(set) var generation = 0
    /// Names the conversation read, for what's kept by row outside the model: another one for each model, and once the file was replaced. Rows
    /// can be equal then (the same offsets) and show something else.
    @ObservationIgnored private(set) var contentID = TranscriptModel.newContentID()
    private static var lastContentID = 0
    private static func newContentID() -> Int {
        lastContentID += 1
        return lastContentID
    }
    /// Rows the user expanded (tool runs, compact summaries). Failing tool runs start expanded.
    var expanded: Set<ByteOffset> = []
    var showUnsupported = false
    /// Debug: failing steps split out into their own expanded group (ADR 0043).
    var splitErrors = false
    /// Opened (or, for failing steps, closed) step results: row id → step indexes.
    var toggledSteps: [ByteOffset: Set<Int>] = [:]
    /// Heights HTML visuals reported, by row id (ADR 0053). Not observed: the table re-measures the row.
    @ObservationIgnored var visualHeights: [ByteOffset: CGFloat] = [:]
    /// A rewind waiting for its prompt (ADR 0059): rows whose first line lies in this byte range are hidden. Lines
    /// the CLI appends later (the new branch) show.
    private(set) var hiddenRange: Range<ByteOffset>?
    /// The prompt being edited in place, and its text.
    var editing: ByteOffset?
    var editText = ""
    /// Bumped when the edited text changes, so the table re-measures that row.
    var editingHeightChanged = 0
    /// Called after the visible rows change (the app reconciles in-flight rows with them).
    @ObservationIgnored var onRowsChanged: (([TranscriptRow]) -> Void)?
    /// Lines in the file of the last few API messages (`TranscriptOutlineBuilder.recentMessageLines`).
    var recentMessageLines: [String: Int] { builder.recentMessageLines }

    @ObservationIgnored private var builder = TranscriptOutlineBuilder()
    @ObservationIgnored private var cache: [ByteOffset: RowContent] = [:]
    /// Whether the app had a failed command stopped, by its step's ID, where the file doesn't say.
    @ObservationIgnored var isStopped: (String) -> Bool = { _ in false }
    @ObservationIgnored private var cacheOrder: [ByteOffset] = []
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var lastKnownSize: Int64 = -1
    static let cacheLimit = 200

    @ObservationIgnored private var fileSource: (any DispatchSourceFileSystemObject)?

    /// A fork that hasn't started yet (ADR 0176): the model reads its parent's file and shows it up to the line the
    /// fork keeps last (`through`; nil: all of it), as the fork will start.
    struct ForkPreview: Equatable {
        var parent: SessionID
        var through: String?
    }
    let preview: ForkPreview?
    /// Set when the fork's own transcript is being read to replace this preview.
    @ObservationIgnored var isBeingReplaced = false

    /// Where a started fork came from (ADR 0176), from the index.
    var forkOrigin: ForkOrigin? {
        didSet { if forkOrigin != oldValue { publish() } }
    }
    /// The Session the "Forked from" line names, and its name (read once: the view asks on every update).
    var forkParent: SessionID? { preview?.parent ?? forkOrigin?.parent }
    var forkParentTitle = ""
    /// The row the "Forked from" line goes under: the last one the fork copied.
    private(set) var forkPoint: ByteOffset?

    init(sessionID: SessionID, fileURL: URL, preview: ForkPreview? = nil, showUnsupported: Bool = false,
         splitErrors: Bool = UserDefaults.standard.bool(forKey: TranscriptModel.splitErrorsKey)) {
        self.sessionID = sessionID
        self.fileURL = fileURL
        self.preview = preview
        self.showUnsupported = showUnsupported
        self.splitErrors = splitErrors
        builder.includeUnsupported = showUnsupported
        builder.splitErrors = splitErrors
    }

    /// The Debug panel's "Split out failing steps" setting.
    nonisolated static let splitErrorsKey = "debugSplitFailingSteps"

    /// Low-latency live tail of the open file (read-model.md, "Live tail"): a vnode source on the file itself,
    /// in addition to the coalesced FSEvents that keep the index current. Reopened after a rewrite.
    func startWatching() {
        stopWatching()
        let fd = open(fileURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let source = self.fileSource else { return }
                let replaced = !source.data.isDisjoint(with: [.delete, .rename])
                Task {
                    await self.refresh()
                    if replaced { self.startWatching() }
                }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        fileSource = source
    }

    var isWatching: Bool { fileSource != nil }

    func stopWatching() {
        fileSource?.cancel()
        fileSource = nil
    }

    /// Reads new bytes (or everything after a rewrite) off the main actor and publishes the new rows.
    func refresh(size: Int64? = nil) async {
        if let size, size == lastKnownSize { return }
        // A change during a refresh must not be lost: remember it and read again when this one finishes.
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        defer {
            refreshing = false
            let waiting = waitingForRead
            waitingForRead = []
            for w in waiting { w.resume() }
        }
        repeat {
            refreshAgain = false
            await refreshOnce()
        } while refreshAgain
    }

    @ObservationIgnored private var refreshAgain = false
    /// The file's size when the read under way began.
    @ObservationIgnored private var readingSize: Int64 = 0
    @ObservationIgnored private var waitingForRead: [CheckedContinuation<Void, Never>] = []

    /// Where the file's edits are, once everything in it now is read. Nil when it couldn't be.
    func editLines() async -> FileChanges.Lines? {
        let size = Int64(FileStat.of(fileURL)?.size ?? 0)
        if refreshing {
            if size != readingSize { refreshAgain = true }
            await withCheckedContinuation { waitingForRead.append($0) }
        } else {
            await refresh(size: size)
        }
        return builder.readOffset > 0 ? builder.edits : nil
    }

    @ObservationIgnored weak var outlines: RecentOutlines?
    @ObservationIgnored private(set) var revision: TranscriptFileReader.Revision?

    // MARK: Closed and opened again (`RecentTranscripts`)

    /// What the table measured of it, for when it's shown again.
    @ObservationIgnored var measured: TranscriptRowHeights.Known?
    @ObservationIgnored var places: ReadingPlaces?
    /// Where the user left it; nil: at its end.
    var place: ReadingPlaces.Place? {
        get { places?[sessionID] }
        set { places?[sessionID] = newValue }
    }

    var outlineBytes: Int { builder.estimatedBytes }

    /// Rows decoded last are kept, within a budget; the others are decoded again when they're shown. Returns what's kept, in bytes.
    func closed() -> Int {
        var kept = 0, bytes = 0
        for id in cacheOrder.reversed() {
            let more = cache[id]?.estimatedBytes ?? 0
            guard kept < Self.closedCacheLimit, bytes + more <= Self.closedCacheBudget else { break }
            kept += 1
            bytes += more
        }
        let extra = cacheOrder.count - kept
        for id in cacheOrder.prefix(extra) { cache.removeValue(forKey: id) }
        cacheOrder.removeFirst(extra)
        return bytes
    }
    static let closedCacheLimit = 60, closedCacheBudget = 1 << 20
    var decodedRows: Int { cacheOrder.count }

    /// Its file is the one it read, or that with more after it, and rows are grouped as the settings say: what it shows holds.
    var isStillItsFile: Bool {
        guard !showUnsupported, splitErrors == UserDefaults.standard.bool(forKey: Self.splitErrorsKey) else { return false }
        guard let revision else { return true }  // nothing read yet
        return TranscriptFileReader(fileURL: fileURL).revision?.continues(revision) == true
    }

    /// Shown again. What was only true of the turn or the rewind then is dropped, as nobody told a closed transcript.
    func reopened(hidden: Range<ByteOffset>?) {
        guard promptSentAfter != nil || hiddenRange != hidden else { return }
        promptSentAfter = nil
        hiddenRange = hidden
        publish()
    }

    func saveOutline() {
        guard let revision, builder.readOffset > 0 else { return }
        outlines?.insert(builder, for: fileURL, revision: revision)
    }

    private func refreshOnce() async {
        var b = builder
        let url = fileURL
        let reader = TranscriptFileReader(fileURL: url)
        let version = reader.revision
        let currentSize = version?.size ?? 0
        readingSize = currentSize
        let replaced = revision.map { version?.continues($0) != true } ?? false
        if replaced || currentSize < Int64(b.readOffset) {
            b = TranscriptOutlineBuilder(includeUnsupported: showUnsupported, splitErrors: splitErrors)  // rewritten: rebuild
        }
        let isCurrent = version.map { outlines?.isCurrent(url, revision: $0) == true } ?? false
        let kept = b.readOffset == 0 ? version.flatMap { outlines?.take(url, revision: $0, matching: b) } : nil
        let start = kept ?? b
        // An outline kept from before has rows whose edits this model hasn't read.
        let editsRead = b.readOffset
        let extended: TranscriptOutlineBuilder
        if let kept, isCurrent {
            extended = kept
        } else {
            let result = await Task.detached(priority: .userInitiated) { () -> TranscriptOutlineBuilder? in
                var copy = start
                do { try reader.extendOutline(&copy) } catch { return nil }
                return copy
            }.value
            guard let result else { return }
            extended = result
        }
        // A large first read churns through many short-lived buffers; give the freed pages back.
        if extended.readOffset > start.readOffset + (4 << 20) { malloc_zone_pressure_relief(nil, 0) }
        lastKnownSize = currentSize
        for row in extended.rows.suffix(max(extended.rows.count - rows.count, 0) + 1) {
            if case .toolRun(_, true) = row { expanded.insert(row.id) }
        }
        // Before the rows show: every row's height depends on its files (ADR 0150).
        let changes = listsChangedFiles ? await ReplyChangedFiles.read(in: extended.rows, from: editsRead, file: url) : [:]
        // The Debug panel switched how rows are grouped meanwhile: `refresh` reads again.
        guard extended.includeUnsupported == showUnsupported, extended.splitErrors == splitErrors else { return }
        if replaced { forgetContent() }
        changedFiles.add(changes, fromStart: editsRead == 0)
        // Together: a transcript closed during the reads above keeps the outline it had, under its own revision.
        revision = version
        builder = extended
        publish(rewritten: replaced)
        onRead?()
    }

    /// The file holds another conversation: whatever was read by offset may be of a line that isn't there any more. Only once the new outline is
    /// ready, so the rows still shown meanwhile aren't read from the new file.
    private func forgetContent() {
        cache.removeAll()
        cacheOrder.removeAll()
        taskLists.removeAll()
        timestamps.removeAll()
        nextStepDraws.removeAll()
        foundBrief = nil
        changedFiles = ReplyChangedFiles()
        contentID = Self.newContentID()
    }

    /// Called after each read of the file (a side chat looks for its first message, ADR 0074).
    @ObservationIgnored var onRead: (() -> Void)?

    /// Rows starting before this offset are hidden: a side chat shows only its own conversation, not the lines
    /// it copied from its original (ADR 0074).
    var hiddenBefore: ByteOffset = 0 {
        didSet { if hiddenBefore != oldValue { publish() } }
    }

    /// A turn is running in this Session (here or elsewhere): its newest Task list and its running step show
    /// (ADR 0105). Set by the transcript view from the Session's Attention state.
    var turnLive = false {
        didSet {
            guard turnLive != oldValue else { return }
            if !turnLive { promptSentAfter = nil }  // the prompt had no row of its own (a `/command`)
            publish()
            if let last = rows.last { evict(last.id) }
            // Whether the last reply group lists its files depends on it.
            changedFiles.forgetLastReply(of: rows)
            generation += 1  // the running step's line changes without a row changing
        }
    }

    /// How far the file was read when the user sent a prompt that isn't in it yet (not how many prompts it had: a rewind takes some away). From then on the turn before it is over:
    /// its next step is a collapsed row and its last reply lists its files. Waiting for the prompt's line, both changed in
    /// between: the card left after the prompt had appeared, and the files went and came back once `turnLive` was set.
    private var promptSentAfter: ByteOffset?
    var promptSent: Bool { promptSentAfter != nil }

    /// The user sent a prompt that starts a turn; false: it couldn't be sent.
    func notePromptSent(_ sent: Bool = true) {
        guard sent != promptSent else { return }
        promptSentAfter = sent ? builder.readOffset : nil
        publish()
        changedFiles.forgetLastReply(of: rows)
        generation += 1
    }

    /// The next step card at the transcript's end, if one shows: ⌘↩ on an empty composer sends its first answer.
    private(set) var shownNextStep: NextStep?
    /// The card the user closed (its row's offset); a later turn's card shows again.
    private var dismissedNextStep: ByteOffset?

    /// The rows of `start_session` calls (ADR 0205).
    struct NestedCall: Equatable { var row: ByteOffset; var toolUse: String }
    private(set) var nestedCalls: [NestedCall] = []

    /// Whether an earlier turn's next step draws anything, by its row's offset. Its result is in by then.
    @ObservationIgnored private var nextStepDraws: [ByteOffset: Bool] = [:]

    private func drawsNextStep(_ r: TranscriptRow) -> Bool {
        if let known = nextStepDraws[r.firstOffset] { return known }
        let draws: Bool
        if case .nextStep = TranscriptRowDecoder.decode(r, reader: TranscriptFileReader(fileURL: fileURL)) { draws = true } else { draws = false }
        nextStepDraws[r.firstOffset] = draws
        return draws
    }

    /// Closes the card at the transcript's end until a later turn ends with another one.
    func dismissNextStep() {
        guard shownNextStep != nil, let last = rows.last, case .nextStep = last else { return }
        dismissedNextStep = last.firstOffset
        publish()
    }

    /// The pull requests the CLI linked to this Session (`pr-link`), first first (ADR 0153): what the PR App tools
    /// start from when they're ported.
    var pullRequests: [PullRequestRef] { builder.pullRequests }

    private func publish(rewritten: Bool = false) {
        PullRequestDirectory.shared.note(builder.pullRequests)
        var all = builder.rows
        if let through = preview?.through, let cut = builder.offset(ofLine: through) {
            all.removeAll { $0.firstOffset > cut }
        }
        if let sent = promptSentAfter, all.contains(where: { $0.isPromptLike && $0.firstOffset >= sent }) { promptSentAfter = nil }
        let shown = TranscriptVisibleRows(turnLive: turnLive, promptSent: promptSent, dismissedNextStep: dismissedNextStep,
                                          hiddenBefore: hiddenBefore, hidden: hiddenRange)
            .rows(of: all, draws: drawsNextStep) { row in
                // Decoded fresh, not from the cache: the call's result can still turn it down ("Not shown").
                if case .nextStep(let card) = TranscriptRowDecoder.decode(row, reader: TranscriptFileReader(fileURL: fileURL)) { card } else { nil }
            }
        let visible = shown.rows
        // The CLI branched (the new prompt landed): its own outline hides the old rows from now on.
        if let hidden = hiddenRange, builder.readOffset > hidden.lowerBound, !builder.rows.contains(where: { hidden.contains($0.firstOffset) }) { hiddenRange = nil }
        if shownNextStep != shown.card { shownNextStep = shown.card }
        let point = forkPoint(in: visible)
        if forkPoint != point { forkPoint = point }
        let calls = visible.compactMap { r -> NestedCall? in
            guard case .nestedSession(let step) = r, let id = step.toolUseID else { return nil }
            return NestedCall(row: r.id, toolUse: id)
        }
        if nestedCalls != calls { nestedCalls = calls }
        if rows != visible || rewritten {
            // The last row may have grown (more lines of one message, a tool result): drop its cached content.
            // Only when something changed: evicting on a no-op refresh left the table measuring that row with
            // the estimate while its cell still showed the old content (clipped).
            if let last = rows.last { evict(last.id) }
            // Rows that changed in place (lines dropped by a branch cut) decode again too.
            let old = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            for r in visible where old[r.id].map({ $0 != r }) == true { evict(r.id) }
            changedFiles.rowsChange(from: rows, to: visible)
            rows = visible
            generation += 1
            onRowsChanged?(rows)
        }
    }

    /// The last row a fork copied (ADR 0176): every row of a preview; for a started fork, the row before its first
    /// prompt after the last copied one (the last row while it has none).
    private func forkPoint(in rows: [TranscriptRow]) -> ByteOffset? {
        if preview != nil { return rows.last?.id }
        guard let copied = forkOrigin?.copiedPrompts,
              let lastCopied = rows.lastIndex(where: { if case .prompt(let uuid?, _) = $0 { copied.contains(uuid) } else { false } })
        else { return nil }
        guard let own = rows[(lastCopied + 1)...].firstIndex(where: \.isPromptLike) else { return rows.last?.id }
        return rows[own - 1].id
    }

    @ObservationIgnored private var foundBrief: ByteOffset?

    /// The row of a nested fork's brief (ADR 0211): the last one, as the copied conversation may hold another.
    func briefRow() -> ByteOffset? {
        if let foundBrief { return foundBrief }
        let reader = TranscriptFileReader(fileURL: fileURL)
        foundBrief = rows.last { r in
            guard r.isPromptLike, case .prompt(let text, _, _) = TranscriptRowDecoder.decode(r, reader: reader) else { return false }
            return NestedBrief(text) != nil
        }?.id
        return foundBrief
    }

    /// The step still running in `row` (ADR 0105): the last tool call without a result, in the transcript's last
    /// step group, while a turn runs. Nil otherwise (a call left without a result by a crash isn't running).
    func runningStep(of row: TranscriptRow) -> Int? {
        guard turnLive, !promptSent, case .toolRun(let steps, _) = row,
              rows.last(where: { if case .toolRun = $0 { true } else { false } })?.id == row.id else { return nil }
        return steps.lastIndex { if case .tool = $0.kind { $0.resultOffset == nil } else { false } }
    }

    /// The range a rewind before `row` hides: the row and everything after it read so far.
    func rangeHidden(from row: TranscriptRow) -> Range<ByteOffset> {
        row.firstOffset..<max(builder.readOffset, row.firstOffset + 1)
    }

    /// Hides the rows starting in `range` (a pending rewind).
    func hide(_ range: Range<ByteOffset>) {
        hiddenRange = range
        publish()
    }

    /// The rows both have stay as the user left them: `other` is the same conversation, up to a rewind.
    func keepOpened(from other: TranscriptModel) {
        let kept = Set(other.rows.map(\.id))
        expanded = expanded.subtracting(kept).union(other.expanded.intersection(kept))
        toggledSteps.merge(other.toggledSteps.filter { kept.contains($0.key) }) { $1 }
        visualHeights.merge(other.visualHeights.filter { kept.contains($0.key) }) { $1 }
    }

    /// Shows the hidden rows again (the rewind was undone).
    func unhide() {
        hiddenRange = nil
        publish()
    }

    // MARK: Turns and their actions (ADR 0059)

    @ObservationIgnored private var groupsGeneration = -1
    @ObservationIgnored private var groupEnds: [Int] = []
    @ObservationIgnored private var indexGeneration = -1
    @ObservationIgnored private var indexByID: [ByteOffset: Int] = [:]

    /// Where a row is in `rows` (a search of every row per row asked about cost a long transcript seconds).
    func index(of row: TranscriptRow) -> Int? {
        if indexGeneration != generation {
            indexGeneration = generation
            indexByID = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        return indexByID[row.id]
    }

    /// The index of the last row of the reply group `index` is in (nil for prompts and compactions).
    func groupEnd(of index: Int) -> Int? {
        if groupsGeneration != generation {
            groupsGeneration = generation
            groupEnds = Array(repeating: -1, count: rows.count)
            var end = -1
            for i in rows.indices.reversed() {
                if rows[i].startsTurn { end = -1; continue }
                // The next step card stands after the reply: the reply's bar stays on its prose.
                if case .nextStep = rows[i] { continue }
                if end < 0 { end = i }
                groupEnds[i] = end
            }
        }
        guard groupEnds.indices.contains(index), groupEnds[index] >= 0 else { return nil }
        return groupEnds[index]
    }

    /// The first row of the reply group ending at `end`.
    func groupStart(of end: Int) -> Int {
        var i = end
        while i > 0, !rows[i - 1].startsTurn { i -= 1 }
        return i
    }

    @ObservationIgnored private var changedFiles = ReplyChangedFiles()
    /// Off for a view without the card (Session search's preview): the edits aren't read.
    @ObservationIgnored var listsChangedFiles = true

    /// The files the reply group ending at `row` changed (ADR 0150): empty unless `row` is the group's last row,
    /// and for the transcript's last group only once its turn is over.
    func turnChanges(for row: TranscriptRow) -> [ReplyFileChange] {
        if let known = changedFiles.known(row) { return known }
        var group: ArraySlice<TranscriptRow> = []
        if let index = index(of: row), groupEnd(of: index) == index,
           !(turnLive && !promptSent && rows[(index + 1)...].allSatisfy({ if case .nextStep = $0 { true } else { false } })) {
            group = rows[groupStart(of: index)...index]
        }
        return changedFiles.changes(of: group, endingAt: row, file: fileURL)
    }

    /// The text of a reply group's prose, as written (Markdown), for Copy.
    func replyText(endingAt end: Int) -> String {
        let reader = TranscriptFileReader(fileURL: fileURL)
        var parts: [String] = []
        for r in rows[groupStart(of: end)...end] {
            guard case .assistantMessage(_, let offsets) = r else { continue }
            for o in offsets {
                guard case .assistant(_, let blocks)? = try? reader.entry(at: o) else { continue }
                for case .text(let t) in blocks { parts.append(t) }
            }
        }
        return parts.joined(separator: "\n\n")
    }

    /// By line, not by row: a row grows.
    @ObservationIgnored private var timestamps: [ByteOffset: Date] = [:]

    /// When a row's last line was written (the action bar's "8 hours ago").
    func timestamp(of row: TranscriptRow) -> Date? {
        guard let last = row.offsets.max() else { return nil }
        if let t = timestamps[last] { return t }
        guard let t = (try? TranscriptFileReader(fileURL: fileURL).entry(at: last))??.metadata?.timestamp else { return nil }
        timestamps[last] = t
        return t
    }

    /// The uuid of the line a fork or rewind before row `index` keeps last: the previous row's last line.
    func anchor(before index: Int) -> String? {
        index > 0 ? lastUUID(of: rows[index - 1]) : nil
    }

    func promptText(of row: TranscriptRow) -> String? {
        if case .prompt(let text, _, _) = content(for: row) { text } else { nil }
    }

    func promptImages(of row: TranscriptRow) -> [ShownImage] {
        if case .prompt(_, _, let images) = content(for: row) { images } else { [] }
    }

    func setShowUnsupported(_ on: Bool) async {
        guard on != showUnsupported else { return }
        showUnsupported = on
        builder = TranscriptOutlineBuilder(includeUnsupported: on, splitErrors: splitErrors)
        lastKnownSize = -1
        await refresh()
    }

    func setSplitErrors(_ on: Bool) async {
        guard on != splitErrors else { return }
        splitErrors = on
        builder = TranscriptOutlineBuilder(includeUnsupported: showUnsupported, splitErrors: on)
        cache.removeAll()
        cacheOrder.removeAll()
        lastKnownSize = -1
        await refresh()
    }

    func toggleStep(_ row: TranscriptRow, _ index: Int) {
        var set = toggledSteps[row.id] ?? []
        if set.contains(index) { set.remove(index) } else { set.insert(index) }
        toggledSteps[row.id] = set
    }

    func toggle(_ row: TranscriptRow) {
        if expanded.contains(row.id) { expanded.remove(row.id) } else { expanded.insert(row.id) }
    }

    /// How far the outline has read: the end the user sees when scrolled to the bottom.
    var readOffset: ByteOffset { builder.readOffset }

    /// What a line of the file shows in its prompt's or reply's row, known before it's decoded.
    func shape(at offset: ByteOffset) -> RowShape? { builder.shapes[offset] }

    func isDecoded(_ row: TranscriptRow) -> Bool { cache[row.id] != nil }

    /// Decoded content for a row, from the cache or by decoding its lines now.
    /// Decoded replies with a pull request link: built again when a PR's title or state arrives (ADR 0177). Rows
    /// not decoded yet get the title when they are.
    func rowsLinkingPullRequests() -> Set<ByteOffset> {
        Set(cache.compactMap { id, content in
            if case .assistant(let blocks, _, _) = content, blocks.contains(where: \.linksPullRequest) { return id }
            return nil
        })
    }

    func content(for row: TranscriptRow) -> RowContent {
        if let hit = cache[row.id] { ScrollCounters.count(\.hits); return hit }
        ScrollCounters.count(\.misses)
        let decoded: RowContent
        if case .taskList(let calls, _) = row {
            decoded = .taskList(taskList(after: calls.last!))
        } else {
            decoded = ScrollCounters.timing(\.decode) { TranscriptRowDecoder.decode(row, reader: TranscriptFileReader(fileURL: fileURL), isStopped: isStopped) }
        }
        cache[row.id] = decoded
        cacheOrder.append(row.id)
        if cacheOrder.count > Self.cacheLimit {
            cache.removeValue(forKey: cacheOrder.removeFirst())
        }
        return decoded
    }

    /// Task lists after each call whose result has arrived, by call: folding resumes from the nearest one.
    @ObservationIgnored private var taskLists: [String: TaskList] = [:]
    private static func key(_ c: TaskListCall) -> String { "\(c.callOffset)|\(c.toolUseID ?? "")" }

    /// The Task list after `call`: every earlier Task list call folded, from the nearest remembered list.
    func taskList(after call: TaskListCall) -> TaskList {
        let calls = builder.taskListCalls
        guard let end = calls.lastIndex(where: { $0.callOffset == call.callOffset && $0.toolUseID == call.toolUseID }) else { return TaskList() }
        var start = end
        while start >= 0, taskLists[Self.key(calls[start])] == nil || calls[start].resultOffset == nil { start -= 1 }
        if start == end, let known = taskLists[Self.key(calls[end])] { return known }
        let from = start >= 0 ? taskLists[Self.key(calls[start])]! : TaskList()
        return TaskLists.fold(Array(calls[(start + 1)...end]), from: from, reader: TranscriptFileReader(fileURL: fileURL)) { c, list in
            // A call still waiting for its result may yet fail: not remembered.
            if c.resultOffset != nil { self.taskLists[Self.key(c)] = list }
        }
    }

    private func evict(_ id: ByteOffset) {
        cache.removeValue(forKey: id)
        cacheOrder.removeAll { $0 == id }
    }

    /// The uuid of a row's last line: where "Fork from Here" cuts (`--resume-session-at`).
    func lastUUID(of row: TranscriptRow) -> String? {
        guard let last = row.offsets.max() else { return nil }
        return (try? TranscriptFileReader(fileURL: fileURL).entry(at: last))??.metadata?.uuid
    }
}
