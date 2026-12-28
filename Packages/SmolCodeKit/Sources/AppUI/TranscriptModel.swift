import AppCore
import Darwin
import Foundation
import ReadModel
import SessionIndex

/// What a row shows once decoded. Built only for rows near the visible range.
enum RowContent: Sendable, Equatable {
    /// `images`: the prompt's images as thumbnails (ADR 0170).
    case prompt(text: String, timestamp: Date?, images: [ShownImage] = [])
    case assistant(blocks: [MarkdownBlock], thinking: String?, unsupportedBlocks: [String])
    case toolRun(summary: String, steps: [StepContent], hasError: Bool)
    case compaction(trigger: String?, preTokens: Int?)
    case compactSummary(text: String)
    case unsupported(type: String?, raw: String)
    /// A `visualize` widget (ADR 0053).
    case visual(title: String, code: String)
    /// Shell commands from the TUI's `!` (ADR 0068).
    case shell(runs: [ShellRun])
    /// The user stopped the turn here.
    case stopped
    /// A goal went on by itself; `text`: what there is to say about it.
    case goalTurn(text: String?)
    /// What a slash command run in the TUI printed, under its prompt.
    case commandOutput(text: String)
    /// The Task list after the row's calls (ADR 0104).
    case taskList(TaskList)
    /// AskUserQuestion's questions and the answers given (ADR 0107). `answered` is false when the user skipped,
    /// declined or stopped it, or its result hasn't arrived.
    case question(items: [QuestionItem], answered: Bool)
    /// The card a turn ends with (ADR 0143): the recap, and the question with its answers.
    case nextStep(NextStep)
    /// A `start_session` call (ADR 0205). What it shows comes from the app (`NestedCard`); `title` is the call's own.
    case nestedSession(title: String)

    struct QuestionItem: Sendable, Equatable {
        var question: String
        var answer: String?
    }
    case missing

    struct StepContent: Sendable, Equatable {
        /// Tool calls show "Show result"; thinking and CLI events show their text with "Show".
        var isToolCall = true
        var name: String
        /// The one input field worth showing (command, file path, pattern, …).
        var detail: String
        var result: String?
        var isError: Bool
        /// Set for Edit / MultiEdit / Write: the step can open its file in the Changes view.
        var changedFile: String? = nil
        /// How a call ended that the user stopped or refused (not a failure): shown instead of the CLI's text.
        var stop: Interruption.ToolStop? = nil
        /// The call's own `description` ("Switch to master and pull"): the running step's line (ADR 0105).
        var activity: String? = nil
        /// When the call was written: the running step's timer.
        var startedAt: Date? = nil
        /// An edit's lines added and removed, for the group's title (ADR 0151). Zero for other steps.
        var added = 0
        var removed = 0
        /// A Write that made a new file ("File created…" result): the title says "Created".
        var created = false
        /// Images in the result (a Read of an image, a screenshot; ADR 0170), without thumbnails until shown.
        var images: [ShownImage] = []
    }
}

/// The open transcript: an outline of rows from metadata (cheap, kept for the whole file) and decoded
/// content for visible rows only (an LRU cache). Grows in place as the JSONL grows.
@MainActor @Observable
final class TranscriptModel {
    let sessionID: SessionID
    let fileURL: URL
    private(set) var rows: [TranscriptRow] = []
    /// Bumped on every outline change; the table view reloads on it.
    private(set) var generation = 0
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
    /// Reply groups (the rows between two prompts) whose rows the pointer is over: drives the action bar.
    @ObservationIgnored let hover = HoverState()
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
    @ObservationIgnored var initialIndexer: SessionIndexer?
    @ObservationIgnored private var revision: TranscriptFileReader.Revision?

    func saveOutline() {
        guard let revision, builder.readOffset > 0 else { return }
        outlines?.insert(builder, for: fileURL, revision: revision)
    }

    private func refreshOnce() async {
        var b = builder
        let url = fileURL
        let reader = TranscriptFileReader(fileURL: url)
        let version = reader.revision
        var indexer = initialIndexer
        initialIndexer = nil
        if let busy = indexer, busy.isBusy {
            // Another Session is being read: this one shows without waiting for it.
            Task { _ = try? await busy.consume(sessionID) }
            indexer = nil
        }
        let currentSize = version?.size ?? 0
        readingSize = currentSize
        let replaced = revision.map { version?.continues($0) != true } ?? false
        if replaced || currentSize < Int64(b.readOffset) {
            b = TranscriptOutlineBuilder(includeUnsupported: showUnsupported, splitErrors: splitErrors)  // rewritten: rebuild
            cache.removeAll()
            cacheOrder.removeAll()
            taskLists.removeAll()
        }
        let isCurrent = version.map { outlines?.isCurrent(url, revision: $0) == true } ?? false
        let kept = b.readOffset == 0 ? version.flatMap { outlines?.take(url, revision: $0, matching: b) } : nil
        let start = kept ?? b
        // An outline kept from before has rows whose edits this model hasn't read.
        let editsRead = b.readOffset
        let extended: TranscriptOutlineBuilder
        if kept != nil, let indexer { Task { _ = try? await indexer.consume(sessionID) } }
        if let kept, isCurrent {
            extended = kept
        } else if kept == nil, let indexer, let shared = try? await indexer.consumeForDisplay(sessionID, fileURL: url, outline: start) {
            extended = shared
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
        let changes = listsChangedFiles ? await Self.readStepChanges(in: extended.rows, from: editsRead, file: url) : [:]
        // The Debug panel switched how rows are grouped meanwhile: `refresh` reads again.
        guard extended.includeUnsupported == showUnsupported, extended.splitErrors == splitErrors else { return }
        if editsRead == 0 { stepChanges = changes } else { stepChanges.merge(changes) { $1 } }
        // Together: a transcript closed during the reads above keeps the outline it had, under its own revision.
        revision = version
        builder = extended
        publish()
        onRead?()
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
            forgetTurnChanges(from: rows.lastIndex(where: Self.isBoundary) ?? 0, of: rows)
            generation += 1  // the running step's line changes without a row changing
        }
    }

    /// How many prompts there were when the user sent one that isn't in the file yet. From then on the turn before it is over:
    /// its next step is a collapsed row and its last reply lists its files. Waiting for the prompt's line, both changed in
    /// between: the card left after the prompt had appeared, and the files went and came back once `turnLive` was set.
    private var promptSentAfter: Int?
    var promptSent: Bool { promptSentAfter != nil }

    /// The user sent a prompt that starts a turn; false: it couldn't be sent.
    func notePromptSent(_ sent: Bool = true) {
        guard sent != promptSent else { return }
        promptSentAfter = sent ? builder.rows.count(where: \.isPromptLike) : nil
        publish()
        forgetTurnChanges(from: rows.lastIndex(where: Self.isBoundary) ?? 0, of: rows)
        generation += 1
    }

    /// The builder's rows minus a pending rewind's hidden range (and a side chat's copied lines), and minus Task
    /// lists: only the running turn's newest one shows, like the desktop app (ADR 0105). Next steps (ADR 0143): the
    /// last turn's last one as the card, only once that turn is over, as the transcript's last row; earlier turns'
    /// stay in place as collapsed rows (ADR 0143).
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
        if case .nextStep = Self.decode(r, reader: TranscriptFileReader(fileURL: fileURL)) { draws = true } else { draws = false }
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

    private func publish() {
        PullRequestDirectory.shared.note(builder.pullRequests)
        var all = builder.rows
        if let through = preview?.through, let cut = builder.offset(ofLine: through) {
            all.removeAll { $0.firstOffset > cut }
        }
        if let sent = promptSentAfter, all.count(where: \.isPromptLike) > sent { promptSentAfter = nil }
        let lastPrompt = promptSent ? all.count : all.lastIndex { $0.isPromptLike } ?? -1
        var visible: [TranscriptRow] = []
        var acrossTaskList = false
        var nextStep: TranscriptRow?
        for (i, r) in all.enumerated() {
            switch r {
            // A question waiting for its answer shows as the live card, not as a row (ADR 0107).
            case .question(let step) where turnLive && step.resultOffset == nil:
                continue
            case .taskList(_, let latest) where !(turnLive && latest && i > lastPrompt):
                acrossTaskList = true
                continue
            // The last turn's next step leaves its place (the steps around it stay one group) and may end the
            // transcript as the card. An earlier turn's stays where it was, as a collapsed row (ADR 0143).
            case .nextStep where i > lastPrompt:
                nextStep = r
                acrossTaskList = true
                continue
            // One that draws no card (a recap alone, refused, failed) leaves no row either.
            case .nextStep where !drawsNextStep(r):
                acrossTaskList = true
                continue
            // Step groups only a left-out Task list split are one group (ADR 0105).
            case .toolRun(let steps, false) where acrossTaskList:
                if case .toolRun(let before, false)? = visible.last {
                    visible[visible.count - 1] = .toolRun(steps: before + steps, hasError: false)
                } else {
                    visible.append(r)
                }
            default:
                visible.append(r)
            }
            acrossTaskList = false
        }
        // Decoded fresh, not from the cache: the call's result can still turn it down ("Not shown").
        var card: NextStep?
        if let nextStep, !turnLive, nextStep.firstOffset != dismissedNextStep,
           case .nextStep(let decoded) = Self.decode(nextStep, reader: TranscriptFileReader(fileURL: fileURL)) {
            visible.append(nextStep)
            card = decoded
        }
        if hiddenBefore > 0 { visible.removeAll { $0.firstOffset < hiddenBefore } }
        if let hidden = hiddenRange {
            visible.removeAll { hidden.contains($0.firstOffset) }
            // The CLI branched (the new prompt landed): its own outline hides the old rows from now on.
            if builder.readOffset > hidden.lowerBound, !builder.rows.contains(where: { hidden.contains($0.firstOffset) }) { hiddenRange = nil }
        }
        if case .nextStep? = visible.last {} else { card = nil }
        if shownNextStep != card { shownNextStep = card }
        let point = forkPoint(in: visible)
        if forkPoint != point { forkPoint = point }
        let calls = visible.compactMap { r -> NestedCall? in
            guard case .nestedSession(let step) = r, let id = step.toolUseID else { return nil }
            return NestedCall(row: r.id, toolUse: id)
        }
        if nestedCalls != calls { nestedCalls = calls }
        if rows != visible {
            // The last row may have grown (more lines of one message, a tool result): drop its cached content.
            // Only when something changed: evicting on a no-op refresh left the table measuring that row with
            // the estimate while its cell still showed the old content (clipped).
            if let last = rows.last { evict(last.id) }
            // Rows that changed in place (lines dropped by a branch cut) decode again too.
            let old = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            for r in visible where old[r.id].map({ $0 != r }) == true { evict(r.id) }
            // A reply group's files depend on its rows and on the rows up to the next prompt: the groups that end
            // before the first changed row (next step cards aside) keep theirs.
            var first = zip(rows.indices, zip(rows, visible)).first { $1.0 != $1.1 }?.0 ?? min(rows.count, visible.count)
            first -= 1
            while first > 0, case .nextStep = rows[first] { first -= 1 }
            forgetTurnChanges(from: max(0, first), of: rows)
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
            guard r.isPromptLike, case .prompt(let text, _, _) = Self.decode(r, reader: reader) else { return false }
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

    /// Whether a row starts a new turn: a prompt, or a compaction (its own boundary).
    private nonisolated static func isBoundary(_ r: TranscriptRow) -> Bool {
        switch r {
        case .prompt, .shell, .compaction, .compactSummary, .commandOutput, .goalTurn: true
        default: false  // a stop ends a turn but doesn't start one
        }
    }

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
                if Self.isBoundary(rows[i]) { end = -1; continue }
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
        while i > 0, !Self.isBoundary(rows[i - 1]) { i -= 1 }
        return i
    }

    /// A file the reply group changed, for the card at its end (ADR 0150): lines added and removed by its edits that
    /// didn't fail, summed over the group.
    struct TurnChange: Equatable, Sendable {
        var path: String
        var added: Int
        var removed: Int
    }

    /// The tool call of an edit step.
    private struct EditCall: Hashable, Sendable { var line: ByteOffset; var toolUse: String }
    /// What each edit step changed, read off the main actor with the outline.
    @ObservationIgnored private var stepChanges: [EditCall: [TurnChange]] = [:]
    /// Off for a view without the card (Session search's preview): the edits aren't read.
    @ObservationIgnored var listsChangedFiles = true

    private nonisolated static func editCalls(in row: TranscriptRow) -> [EditCall] {
        guard case .toolRun(let steps, _) = row else { return [] }
        return steps.compactMap { s in
            guard FileChanges.editToolNames.contains(s.name), !s.isError, let id = s.toolUseID else { return nil }
            return EditCall(line: s.callOffset, toolUse: id)
        }
    }

    private nonisolated static func readChanges(of call: EditCall, _ reader: TranscriptFileReader) -> [TurnChange] {
        guard case .assistant(_, let blocks)? = try? reader.entry(at: call.line) else { return [] }
        var changes: [TurnChange] = []
        for case .toolUse(let id, let name, let input) in blocks where id == call.toolUse {
            for (path, edit) in FileChanges.edits(name: name, id: id, input: input, offset: call.line, failed: false) {
                add(TurnChange(path: path, added: edit.lines.count { $0.kind == .added }, removed: edit.lines.count { $0.kind == .removed }), to: &changes)
            }
        }
        return changes
    }

    private nonisolated static func add(_ change: TurnChange, to changes: inout [TurnChange]) {
        if let i = changes.firstIndex(where: { $0.path == change.path }) {
            changes[i].added += change.added
            changes[i].removed += change.removed
        } else {
            changes.append(change)
        }
    }

    /// The edit steps whose calls were written at `start` or later, a few at a time: a long Session has hundreds.
    private nonisolated static func readStepChanges(in rows: [TranscriptRow], from start: ByteOffset, file: URL) async -> [EditCall: [TurnChange]] {
        await Task.detached(priority: .userInitiated) {
            var calls: [EditCall] = []
            for r in rows.reversed() {
                if r.firstOffset < start, isBoundary(r) { break }  // the turns before were read already
                calls += editCalls(in: r).filter { $0.line >= start }
            }
            guard !calls.isEmpty else { return [:] }
            let reader = TranscriptFileReader(fileURL: file)
            let size = max(16, (calls.count + 3) / 4)
            return await withTaskGroup(of: [(EditCall, [TurnChange])].self) { group in
                for from in stride(from: 0, to: calls.count, by: size) {
                    let part = calls[from..<min(from + size, calls.count)]
                    group.addTask { part.map { ($0, readChanges(of: $0, reader)) } }
                }
                var all: [EditCall: [TurnChange]] = [:]
                for await part in group { for (call, changes) in part { all[call] = changes } }
                return all
            }
        }.value
    }

    /// By row: kept across updates (a streaming turn changes the transcript ten times a second, and the groups before it
    /// don't change); `publish` forgets the rows from the first one that changed, `turnLive` the last group's.
    @ObservationIgnored private var turnChangesCache: [ByteOffset: [TurnChange]] = [:]

    private func forgetTurnChanges(from index: Int, of rows: [TranscriptRow]) {
        guard !turnChangesCache.isEmpty, index < rows.count else { return }
        for r in rows[index...] { turnChangesCache.removeValue(forKey: r.id) }
    }

    /// The files the reply group ending at `row` changed (ADR 0150): empty unless `row` is the group's last row,
    /// and for the transcript's last group only once its turn is over.
    func turnChanges(for row: TranscriptRow) -> [TurnChange] {
        if let cached = turnChangesCache[row.id] { return cached }
        var changes: [TurnChange] = []
        if let index = index(of: row), groupEnd(of: index) == index,
           !(turnLive && !promptSent && rows[(index + 1)...].allSatisfy({ if case .nextStep = $0 { true } else { false } })) {
            for r in rows[groupStart(of: index)...index] {
                for call in Self.editCalls(in: r) {
                    let step = stepChanges[call] ?? Self.readChanges(of: call, TranscriptFileReader(fileURL: fileURL))
                    stepChanges[call] = step
                    for change in step { Self.add(change, to: &changes) }
                }
            }
        }
        turnChangesCache[row.id] = changes
        return changes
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

    @ObservationIgnored private var timestamps: [ByteOffset: Date] = [:]

    /// When a row's last line was written (the action bar's "8 hours ago").
    func timestamp(of row: TranscriptRow) -> Date? {
        if let t = timestamps[row.id] { return t }
        guard let last = row.offsets.max(), let t = (try? TranscriptFileReader(fileURL: fileURL).entry(at: last))??.metadata?.timestamp
        else { return nil }
        timestamps[row.id] = t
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

    /// How long a reply's text is, known before it's decoded.
    func replyLength(_ offsets: [ByteOffset]) -> Int { offsets.reduce(0) { $0 + (builder.replyLengths[$1] ?? 0) } }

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
        if let hit = cache[row.id] { return hit }
        let decoded: RowContent
        if case .taskList(let calls, _) = row {
            decoded = .taskList(taskList(after: calls.last!))
        } else {
            decoded = Self.decode(row, reader: TranscriptFileReader(fileURL: fileURL), isStopped: isStopped)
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

    // MARK: Decoding

    /// The uuid of a row's last line: where "Fork from Here" cuts (`--resume-session-at`).
    func lastUUID(of row: TranscriptRow) -> String? {
        guard let last = row.offsets.max() else { return nil }
        return (try? TranscriptFileReader(fileURL: fileURL).entry(at: last))??.metadata?.uuid
    }

    nonisolated static func decode(_ row: TranscriptRow, reader: TranscriptFileReader, isStopped: (String) -> Bool = { _ in false }) -> RowContent {
        func entry(_ o: ByteOffset) -> TranscriptEntry? { try? reader.entry(at: o) }
        func resultEntry(_ o: ByteOffset) -> TranscriptEntry? { try? reader.resultEntry(at: o) }
        switch row {
        case .shell(let offsets):
            let text = offsets.compactMap { o -> String? in
                if case .userPrompt(_, let t)? = entry(o) { t } else { nil }
            }.joined(separator: "\n")
            return .shell(runs: ShellBlocks.split(text).runs)
        case .prompt(_, let o):
            guard case .userPrompt(let m, let text)? = entry(o) else { return .missing }
            return .prompt(text: text, timestamp: m.timestamp,
                           images: m.imageCount > 0 ? ShownImage.ofLine(reader, at: o) : [])
        case .assistantMessage(_, let offsets):
            var text: [String] = []
            var thinking: [String] = []
            var unknown: [String] = []
            for o in offsets {
                guard case .assistant(_, let blocks)? = entry(o) else { continue }
                for b in blocks {
                    switch b {
                    case .text(let t): text.append(t)
                    case .thinking(let t) where !t.isEmpty: thinking.append(t)
                    case .unsupported(let type): unknown.append(type ?? "?")
                    default: break
                    }
                }
            }
            return .assistant(blocks: MarkdownBlocks.parse(text.joined(separator: "\n\n")),
                              thinking: thinking.isEmpty ? nil : thinking.joined(separator: "\n\n"),
                              unsupportedBlocks: unknown)
        case .toolRun(let steps, let hasError):
            let contents = steps.map { step -> RowContent.StepContent in
                switch step.kind {
                case .thinking:
                    var text: [String] = []
                    if case .assistant(_, let blocks)? = entry(step.callOffset) {
                        for case .thinking(let t) in blocks where !t.isEmpty { text.append(t) }
                    }
                    return .init(isToolCall: false, name: "Thinking", detail: "",
                                 result: text.isEmpty ? nil : String(text.joined(separator: "\n\n").prefix(20_000)), isError: false)
                case .event(let label):
                    var detail = label
                    var body: String?
                    if case .userPrompt(let m, let text)? = entry(step.callOffset) {
                        let event = CLIEvent(text, originKind: m.originKind)
                        detail = event.summary ?? label
                        body = String(NestedSessions.body(text).prefix(20_000))
                    }
                    return .init(isToolCall: false, name: step.name, detail: detail, result: body, isError: step.isError)
                case .tool:
                    break
                }
                var detail = ""
                var changedFile: String?
                var activity: String?
                var startedAt: Date?
                var added = 0, removed = 0
                if case .assistant(let m, let blocks)? = entry(step.callOffset) {
                    startedAt = m.timestamp
                    for case .toolUse(let id, let name, let input) in blocks where id == step.toolUseID || step.toolUseID == nil {
                        detail = stepDetail(step.name, input)
                        activity = input["description"]?.stringValue.flatMap { $0.isEmpty ? nil : String($0.prefix(200)) }
                        if FileChanges.editToolNames.contains(name) {
                            changedFile = input["file_path"]?.stringValue
                            for (_, edit) in FileChanges.edits(name: name, id: id, input: input, offset: step.callOffset, failed: false) {
                                added += edit.lines.filter { $0.kind == .added }.count
                                removed += edit.lines.filter { $0.kind == .removed }.count
                            }
                        }
                    }
                }
                var result: String?
                var images: [ShownImage] = []
                if let r = step.resultOffset, case .toolResults(_, let results)? = resultEntry(r) {
                    let match = results.first { $0.toolUseID == step.toolUseID } ?? results.first
                    result = match?.text
                    if let match, match.imageCount > 0 {
                        images = ShownImage.ofToolResult(file: reader.fileURL, offset: r, toolUseID: match.toolUseID,
                                                         count: match.imageCount)
                    }
                }
                // The CLI's rejection text speaks to the model ("STOP what you are doing…"): the user sees a quiet
                // "Stopped" or "Declined", and only what they said themselves.
                if step.isError, let r = result, let stop = Interruption.toolStop(r) ?? (step.toolUseID.map(isStopped) == true ? .stopped : nil) {
                    let note: String? = switch stop {
                    case .declined(let n): n
                    case .blocked(let reason): reason.map { "Auto mode blocked it: \($0)" }
                    case .stopped: nil
                    }
                    return .init(name: step.name, detail: detail, result: note.map { String($0.prefix(20_000)) }, isError: false,
                                 changedFile: nil, stop: stop, activity: activity, startedAt: startedAt)
                }
                return .init(name: step.name, detail: detail, result: result.map { String($0.prefix(20_000)) }, isError: step.isError,
                             changedFile: changedFile, activity: activity, startedAt: startedAt,
                             added: step.isError ? 0 : added, removed: step.isError ? 0 : removed,
                             created: step.name == "Write" && result?.hasPrefix("File created") == true, images: images)
            }
            return .toolRun(summary: Self.title(steps, contents, markFailures: hasError), steps: contents, hasError: hasError)
        case .question(let step):
            var questions: [String] = []
            if case .assistant(_, let blocks)? = entry(step.callOffset) {
                for case .toolUse(let id, _, let input) in blocks where id == step.toolUseID {
                    questions = (input["questions"]?.arrayValue ?? []).compactMap { $0["question"]?.stringValue }
                }
            }
            var answers: [String: String] = [:]
            if !step.isError, let r = step.resultOffset, case .toolResults(_, let results)? = resultEntry(r),
               let result = results.first(where: { $0.toolUseID == step.toolUseID }) {
                answers = result.answers ?? Questions.answers(in: result.text, questions: questions)
            }
            return .question(items: questions.map { RowContent.QuestionItem(question: $0, answer: answers[$0].flatMap { $0.isEmpty ? nil : $0 }) },
                             answered: !answers.isEmpty)
        case .nestedSession(let step):
            guard case .assistant(_, let blocks)? = entry(step.callOffset) else { return .missing }
            for case .toolUse(let id, _, let input) in blocks where id == step.toolUseID {
                return .nestedSession(title: input["title"]?.stringValue ?? "Nested Session")
            }
            return .nestedSession(title: "Nested Session")
        case .nextStep(let step):
            guard case .assistant(_, let blocks)? = entry(step.callOffset) else { return .missing }
            var result: ToolResult?
            if let r = step.resultOffset, case .toolResults(_, let results)? = resultEntry(r) {
                result = results.first { $0.toolUseID == step.toolUseID }
            }
            for case .toolUse(let id, _, let input) in blocks where id == step.toolUseID {
                if let card = NextSteps.card(input: input, result: result) { return .nextStep(card) }
            }
            return .missing
        case .goalTurn(_, .turn): return .goalTurn(text: nil)
        case .goalTurn(_, .resumed): return .goalTurn(text: "Goal resumed")
        case .goalTurn(let o, .note(let start)):
            guard case .userPrompt(_, let text)? = entry(o) else { return .goalTurn(text: nil) }
            return .goalTurn(text: "Not yet: " + text.dropFirst(start))
        case .compaction(let o, _, let before):
            guard case .system(_, let s)? = entry(o) else { return .compaction(trigger: nil, preTokens: before) }
            return .compaction(trigger: s.compact?.trigger, preTokens: s.compact?.preTokens ?? before)
        case .compactSummary(let o):
            guard case .userPrompt(_, let text)? = entry(o) else { return .missing }
            return .compactSummary(text: text)
        case .visual(let o, let toolUseID):
            guard case .assistant(_, let blocks)? = entry(o) else { return .missing }
            for case .toolUse(let id, _, let input) in blocks where id == toolUseID {
                guard let code = input["widget_code"]?.stringValue else { break }
                return .visual(title: input["title"]?.stringValue ?? "Visual", code: code)
            }
            return .missing
        case .stopped:
            return .stopped
        case .commandOutput(let o):
            guard case .userPrompt(_, let text)? = entry(o), let out = SlashCommandText.output(text) else { return .missing }
            return .commandOutput(text: out)
        case .taskList:
            return .missing  // decoded by `content(for:)`, which knows the earlier calls
        case .unsupported(let o, let type):
            let raw = (try? reader.rawLine(at: o)).flatMap { $0 }.map { String(decoding: $0.prefix(4000), as: UTF8.self) } ?? ""
            return .unsupported(type: type, raw: raw)
        }
    }

    /// A group's title: one command reads as its description, finished ("Pulled master", ADR 0107), or as
    /// written when it failed or doesn't start with a known verb; otherwise the summary ("Ran 2 commands, …").
    nonisolated static func title(_ steps: [ToolStep], _ contents: [RowContent.StepContent], markFailures: Bool) -> String {
        // One file edited reads with its name, like the desktop app (ADR 0151): "edited app-routes.ts".
        let edits = contents.filter { $0.changedFile != nil }
        let oneEdit = edits.count == 1 ? edits[0].changedFile.map { (edits[0].created ? "created " : "edited ") + ($0 as NSString).lastPathComponent } : nil
        let summary = ToolRunSummary.text(for: steps, markFailures: markFailures, oneEdit: oneEdit)
        let visible = steps.indices.filter { i in
            switch steps[i].kind {
            case .thinking: false
            case .event: true
            case .tool: !ToolRunSummary.isHiddenStep(steps[i].name)
            }
        }
        guard visible.count == 1, let i = visible.first, case .tool = steps[i].kind, steps[i].resultOffset != nil,
              let activity = contents[i].activity else { return summary }
        if contents[i].isError || contents[i].stop != nil { return activity }
        return ActivityPhrase.forms(activity)?.done ?? activity
    }

    nonisolated static func stepDetail(_ name: String, _ input: JSONValue) -> String {
        for key in ["command", "file_path", "notebook_path", "pattern", "url", "query", "description", "prompt"] {
            if let v = input[key]?.stringValue { return String(v.prefix(300)) }
        }
        return ""
    }
}


/// Which reply groups the pointer is over. A count per group, so moving between two rows of one group never
/// flickers whichever of exit and enter comes first.
@MainActor @Observable
final class HoverState {
    private var counts: [ByteOffset: Int] = [:]

    func set(_ group: ByteOffset, _ inside: Bool) {
        counts[group, default: 0] += inside ? 1 : -1
        if counts[group]! <= 0 { counts[group] = nil }
    }

    func contains(_ group: ByteOffset) -> Bool { counts[group] != nil }
}
