import AppCore
import Darwin
import Foundation
import ReadModel
import SessionIndex

/// What a row shows once decoded. Built only for rows near the visible range.
enum RowContent: Sendable, Equatable {
    case prompt(text: String, timestamp: Date?)
    case assistant(blocks: [MarkdownBlock], thinking: String?, unsupportedBlocks: [String])
    case toolRun(summary: String, steps: [StepContent], hasError: Bool)
    case compaction(trigger: String?, preTokens: Int?)
    case compactSummary(text: String)
    case unsupported(type: String?, raw: String)
    /// A `visualize` widget (ADR 0053).
    case visual(title: String, code: String)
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

    @ObservationIgnored private var builder = TranscriptOutlineBuilder()
    @ObservationIgnored private var cache: [ByteOffset: RowContent] = [:]
    @ObservationIgnored private var cacheOrder: [ByteOffset] = []
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var lastKnownSize: Int64 = -1
    static let cacheLimit = 200

    @ObservationIgnored private var fileSource: (any DispatchSourceFileSystemObject)?

    init(sessionID: SessionID, fileURL: URL, showUnsupported: Bool = false,
         splitErrors: Bool = UserDefaults.standard.bool(forKey: TranscriptModel.splitErrorsKey)) {
        self.sessionID = sessionID
        self.fileURL = fileURL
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
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            await refreshOnce()
        } while refreshAgain
    }

    @ObservationIgnored private var refreshAgain = false

    private func refreshOnce() async {
        var b = builder
        let url = fileURL
        let currentSize = Int64(FileStat.of(url)?.size ?? 0)
        if currentSize < Int64(b.readOffset) {
            b = TranscriptOutlineBuilder(includeUnsupported: showUnsupported, splitErrors: splitErrors)  // rewritten: rebuild
            cache.removeAll()
            cacheOrder.removeAll()
        }
        let start = b
        let extended = await Task.detached(priority: .userInitiated) { () -> TranscriptOutlineBuilder? in
            var copy = start
            do { try TranscriptFileReader(fileURL: url).extendOutline(&copy) } catch { return nil }
            return copy
        }.value
        guard let extended else { return }
        // A large first read churns through many short-lived buffers; give the freed pages back.
        if extended.readOffset - start.readOffset > 4 << 20 { malloc_zone_pressure_relief(nil, 0) }
        lastKnownSize = currentSize
        for row in extended.rows.suffix(max(extended.rows.count - rows.count, 0) + 1) {
            if case .toolRun(_, true) = row { expanded.insert(row.id) }
        }
        builder = extended
        if rows != extended.rows {
            // The last row may have grown (more lines of one message, a tool result): drop its cached content.
            // Only when something changed: evicting on a no-op refresh left the table measuring that row with
            // the estimate while its cell still showed the old content (clipped).
            if let last = rows.last { evict(last.id) }
            rows = extended.rows
            generation += 1
        }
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

    func isDecoded(_ row: TranscriptRow) -> Bool { cache[row.id] != nil }

    /// Decoded content for a row, from the cache or by decoding its lines now.
    func content(for row: TranscriptRow) -> RowContent {
        if let hit = cache[row.id] { return hit }
        let decoded = Self.decode(row, reader: TranscriptFileReader(fileURL: fileURL))
        cache[row.id] = decoded
        cacheOrder.append(row.id)
        if cacheOrder.count > Self.cacheLimit {
            cache.removeValue(forKey: cacheOrder.removeFirst())
        }
        return decoded
    }

    private func evict(_ id: ByteOffset) {
        cache.removeValue(forKey: id)
        cacheOrder.removeAll { $0 == id }
    }

    // MARK: Decoding

    /// The uuid of a reply's last line: where "Fork from Here" cuts (`--resume-session-at`).
    func lastUUID(of row: TranscriptRow) -> String? {
        guard case .assistantMessage(_, let offsets) = row, let last = offsets.last,
              case .assistant(let m, _)? = try? TranscriptFileReader(fileURL: fileURL).entry(at: last) else { return nil }
        return m.uuid
    }

    nonisolated static func decode(_ row: TranscriptRow, reader: TranscriptFileReader) -> RowContent {
        func entry(_ o: ByteOffset) -> TranscriptEntry? { try? reader.entry(at: o) }
        switch row {
        case .prompt(_, let o):
            guard case .userPrompt(let m, let text)? = entry(o) else { return .missing }
            return .prompt(text: text, timestamp: m.timestamp)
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
                        body = String(text.prefix(20_000))
                    }
                    return .init(isToolCall: false, name: step.name, detail: detail, result: body, isError: step.isError)
                case .tool:
                    break
                }
                var detail = ""
                var changedFile: String?
                if case .assistant(_, let blocks)? = entry(step.callOffset) {
                    for case .toolUse(let id, let name, let input) in blocks where id == step.toolUseID || step.toolUseID == nil {
                        detail = stepDetail(step.name, input)
                        if FileChanges.editToolNames.contains(name) { changedFile = input["file_path"]?.stringValue }
                    }
                }
                var result: String?
                if let r = step.resultOffset, case .toolResults(_, let results)? = entry(r) {
                    result = results.first { $0.toolUseID == step.toolUseID }?.text ?? results.first?.text
                }
                return .init(name: step.name, detail: detail, result: result.map { String($0.prefix(20_000)) }, isError: step.isError,
                             changedFile: changedFile)
            }
            return .toolRun(summary: ToolRunSummary.text(for: steps, markFailures: hasError), steps: contents, hasError: hasError)
        case .compaction(let o, _, _):
            guard case .system(_, let s)? = entry(o) else { return .compaction(trigger: nil, preTokens: nil) }
            return .compaction(trigger: s.compact?.trigger, preTokens: s.compact?.preTokens)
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
        case .unsupported(let o, let type):
            let raw = (try? reader.rawLine(at: o)).flatMap { $0 }.map { String(decoding: $0.prefix(4000), as: UTF8.self) } ?? ""
            return .unsupported(type: type, raw: raw)
        }
    }

    nonisolated static func stepDetail(_ name: String, _ input: JSONValue) -> String {
        for key in ["command", "file_path", "notebook_path", "pattern", "url", "query", "description", "prompt"] {
            if let v = input[key]?.stringValue { return String(v.prefix(300)) }
        }
        return ""
    }
}

