import AppCore
import Foundation

/// Reads one JSONL transcript from disk, Claude Code's or Codex's (`TranscriptFormat`). Opens the file read-only and never
/// writes anything.
///
/// A Codex conversation can span several files (`CodexRollout.segments`). They read as one, and every offset here counts from
/// the start of the first.
public struct TranscriptFileReader: TranscriptReading {
    public let fileURL: URL
    public let chunkSize: Int
    public let format: TranscriptFormat
    private let segments: [CodexRollout.Segment]

    public init(fileURL: URL, chunkSize: Int = LineScanner.defaultChunkSize) {
        self.fileURL = fileURL
        format = .of(fileURL)
        self.chunkSize = chunkSize
        segments = format == .codex ? CodexRollout.segments(of: fileURL) : [.init(url: fileURL, start: 0, end: nil)]
    }

    /// The threads whose files it reads: a Codex line can be of another one.
    private var threads: Set<String> { format == .codex ? Set(segments.compactMap { CodexRollout.threadID(of: $0.url) }) : [] }

    /// `LineScanner.scan` over the whole conversation.
    @discardableResult
    private func scan(from start: ByteOffset, upTo end: ByteOffset? = nil, skip: (String?) -> Bool = { _ in false },
                      peak: ((Int) -> Void)? = nil, body: (Line) throws -> Bool) throws -> ByteOffset {
        var consumed = start
        var stopped = false
        for segment in segments where !stopped {
            if let segmentEnd = segment.end, segmentEnd <= start { continue }
            if let end, segment.start >= end { break }
            let last = [end, segment.end].compactMap(\.self).min()
            var scanner = LineScanner(fileURL: segment.url, chunkSize: chunkSize)
            let from = max(start, segment.start)
            consumed = try segment.start + scanner.scan(from: from - segment.start, upTo: last.map { $0 - segment.start }, skip: skip) { line in
                let shifted = segment.start == 0 ? line : Line(offset: segment.start + line.offset, length: line.length, type: line.type, bytes: line.bytes)
                let more = try body(shifted)
                stopped = !more
                return more
            }
            peak?(scanner.peakLineBufferBytes)
        }
        return consumed
    }

    public func readMetadata(from offset: ByteOffset = 0, upTo end: ByteOffset? = nil) throws -> ReadResult<EntryMetadata> {
        try readMetadata(from: offset, upTo: end, stopAfter: { _ in false })
    }

    /// Metadata decode that stops after the first entry for which `stopAfter` returns true.
    public func readMetadata(
        from offset: ByteOffset, upTo end: ByteOffset?, stopAfter: (EntryMetadata) -> Bool
    ) throws -> ReadResult<EntryMetadata> {
        let decoder = LineDecoder(format, threads)
        var result = ReadResult<EntryMetadata>(items: [], newOffset: offset, unsupported: [], skippedCount: 0)
        result.newOffset = try scan(from: offset, upTo: end, skip: skipForMetadata, peak: { result.peakLineBufferBytes = max(result.peakLineBufferBytes, $0) }) { line in
            guard line.bytes != nil else { result.skippedCount += 1; return true }
            switch decoder.metadata(line) {
            case .decoded(let entries):
                result.items += entries
                return !entries.contains(where: stopAfter)
            case .unsupported(let u): result.unsupported.append(u)
            }
            return true
        }
        return result
    }

    public func readEntries(from offset: ByteOffset = 0, upTo end: ByteOffset? = nil) throws -> ReadResult<TranscriptEntry> {
        let decoder = LineDecoder(format, threads)
        var result = ReadResult<TranscriptEntry>(items: [], newOffset: offset, unsupported: [], skippedCount: 0)
        result.newOffset = try scan(from: offset, upTo: end, skip: skipAlways, peak: { result.peakLineBufferBytes = max(result.peakLineBufferBytes, $0) }) { line in
            guard line.bytes != nil else { result.skippedCount += 1; return true }
            let entry = decoder.entry(line)
            if case .unsupported(let u) = entry { result.unsupported.append(u) }
            result.items.append(entry)
            return true
        }
        return result
    }

    /// Streaming metadata decode: `body` sees each entry and nothing is accumulated, so memory stays flat
    /// for any file size. Returns the offset past the last complete line.
    @discardableResult
    public func forEachMetadata(
        from offset: ByteOffset = 0, upTo end: ByteOffset? = nil,
        _ body: (EntryMetadata) throws -> Void, unsupported: (UnsupportedLine) -> Void = { _ in }
    ) throws -> ByteOffset {
        let decoder = LineDecoder(format, threads)
        return try scan(from: offset, upTo: end, skip: skipForMetadata) { line in
            guard line.bytes != nil else { return true }
            switch decoder.metadata(line) {
            case .decoded(let entries): for m in entries { try body(m) }
            case .unsupported(let u): unsupported(u)
            }
            return true
        }
    }

    /// Streaming full decode: `body` sees each entry; nothing is accumulated.
    @discardableResult
    public func forEachEntry(from offset: ByteOffset = 0, upTo end: ByteOffset? = nil,
                             _ body: (TranscriptEntry) throws -> Void) throws -> ByteOffset {
        let decoder = LineDecoder(format, threads)
        return try scan(from: offset, upTo: end, skip: skipForMetadata) { line in
            guard line.bytes != nil else { return true }
            try body(decoder.entry(line))
            return true
        }
    }

    /// Head read for indexing: metadata from the start up to and including the first real prompt
    /// (the first line is usually `session-owner`, not a prompt; cli-facts.md).
    public func readHead() throws -> ReadResult<EntryMetadata> {
        try readMetadata(from: 0, upTo: nil, stopAfter: \.isRealPrompt)
    }

    /// Bounded tail read: metadata of the complete lines in the last `maxBytes` of the file, starting at a
    /// line boundary. Gives the current title and last activity of a large file without reading the middle.
    public func readTail(maxBytes: UInt64 = 64 * 1024) throws -> ReadResult<EntryMetadata> {
        let size = try FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? UInt64 ?? 0
        let own = segments.last?.start ?? 0  // what comes before a Codex file isn't its tail
        guard size > maxBytes else { return try readMetadata(from: own) }
        var start = size - maxBytes
        // Align to the start of a line: unless the byte before `start` is a newline, drop the first line.
        let handle = try FileHandle(forReadingFrom: fileURL)
        try handle.seek(toOffset: start - 1)
        let previous = try handle.read(upToCount: 1)
        try handle.close()
        if previous?.first != 0x0A {
            var lineEnd: ByteOffset?
            // Skip everything in the first (partial) line without buffering it.
            try scan(from: own + start, skip: { _ in true }) { line in lineEnd = line.endOffset - own; return false }
            guard let lineEnd else { return ReadResult(items: [], newOffset: own + size, unsupported: [], skippedCount: 0) }
            start = lineEnd
        }
        return try readMetadata(from: own + start)
    }

    /// Full decode of the single line starting at `offset` (for rows decoded on demand around the visible range).
    public func entry(at offset: ByteOffset) throws -> TranscriptEntry? {
        var found: TranscriptEntry?
        try scan(from: offset) { line in
            found = LineDecoder(format, threads).entry(line)
            return false
        }
        return found
    }

    /// The tool results in the line at `offset`. Codex writes a call and its result as one line, so there the line's
    /// `entry(at:)` is the call; Claude Code's results have a line of their own.
    public func resultEntry(at offset: ByteOffset) throws -> TranscriptEntry? {
        guard format == .codex else { return try entry(at: offset) }
        var found: TranscriptEntry?
        try scan(from: offset) { line in
            found = CodexDecoder(threads: threads).result(line)
            return false
        }
        return found
    }

    /// Full decode of the lines starting at `offsets`, in one sequential pass with one buffer (many
    /// `entry(at:)` calls would each allocate a chunk). `body` sees them in file order.
    public func forEachEntry(at offsets: [ByteOffset], _ body: (TranscriptEntry) throws -> Void) throws {
        guard let first = offsets.min(), let last = offsets.max() else { return }
        let wanted = Set(offsets)
        let decoder = LineDecoder(format, threads)
        try scan(from: first, skip: skipAlways) { line in
            if wanted.contains(line.offset) { try body(decoder.entry(line)) }
            return line.offset < last
        }
    }

    /// The raw bytes of the line starting at `offset` (the debug view's "unsupported" rows).
    public func rawLine(at offset: ByteOffset) throws -> Data? {
        var found: Data?
        try scan(from: offset) { line in
            found = line.bytes
            return false
        }
        return found
    }

    /// The turns of a Codex conversation, inherited ones too.
    public func codexTurns() throws -> CodexTurns {
        var turns = CodexTurns()
        let json = JSONDecoder()
        try scan(from: 0, skip: { $0 != nil && $0 != "event_msg" }) { line in
            if let bytes = line.bytes, let payload = (try? json.decode(JSONValue.self, from: bytes))?["payload"] { turns.append(payload) }
            return true
        }
        return turns
    }

    private func skipAlways(_ type: String?) -> Bool {
        type.map((format == .codex ? CodexDecoder.skipped : KnownEntryType.skippedAlways).contains) ?? false
    }

    private func skipForMetadata(_ type: String?) -> Bool {
        type.map((format == .codex ? CodexDecoder.skipped : KnownEntryType.skippedForMetadata).contains) ?? false
    }
}

/// The decoder of a file's format. A line can hold several entries (`CodexDecoder`).
private enum LineDecoder {
    case claudeCode(EntryDecoder)
    case codex(CodexDecoder)

    init(_ format: TranscriptFormat, _ threads: Set<String>) {
        self = switch format {
        case .claudeCode: .claudeCode(EntryDecoder())
        case .codex: .codex(CodexDecoder(threads: threads))
        }
    }

    func metadata(_ line: Line) -> EntryDecoder.Outcome<[EntryMetadata]> {
        switch self {
        case .claudeCode(let d):
            switch d.metadata(line) {
            case .decoded(let m): .decoded([m])
            case .unsupported(let u): .unsupported(u)
            }
        case .codex(let d): d.metadata(line)
        }
    }

    func entry(_ line: Line) -> TranscriptEntry {
        switch self {
        case .claudeCode(let d): d.entry(line)
        case .codex(let d): d.entry(line)
        }
    }
}

extension TranscriptFileReader {
    /// An outline depends on every file in a fork's history. Keep sub-millisecond changes here,
    /// even though the persistent index rounds timestamps.
    package struct Revision: Equatable, Sendable {
        fileprivate var parts: [Part]

        package var size: Int64 {
            guard let last = parts.last else { return 0 }
            return Int64(last.segment.start) + last.size
        }

        /// Whether the conversation is `old`'s, or `old`'s with more after it. A larger file alone doesn't say so: it can have
        /// been rewritten in place. So this reads what's now where `old` ended.
        package func continues(_ old: Revision) -> Bool {
            guard self != old else { return true }
            guard let last = parts.last, let previous = old.parts.last else { return false }
            return last.size > previous.size && last.device == previous.device && last.inode == previous.inode
                && last.segment == previous.segment && parts.dropLast() == old.parts.dropLast()
                && previous.tail != nil && Part.tail(of: last.segment.url, upTo: previous.size) == previous.tail
        }
    }

    fileprivate struct Part: Equatable, Sendable {
        fileprivate var segment: CodexRollout.Segment
        fileprivate var device: dev_t
        fileprivate var inode: ino_t
        fileprivate var size: off_t
        fileprivate var seconds: Int
        fileprivate var nanos: Int
        /// The last bytes before `size`: several lines, or part of a long one. Nil: not read, or what a fork took.
        fileprivate var tail: Data?

        fileprivate static func tail(of url: URL, upTo size: off_t) -> Data? {
            let count = Int(min(size, 4096))
            guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? file.close() }
            guard (try? file.seek(toOffset: UInt64(size) - UInt64(count))) != nil,
                  let data = count == 0 ? Data() : try? file.read(upToCount: count), data.count == count else { return nil }
            return data
        }
    }

    package var revision: Revision? {
        var result: [Part] = []
        for segment in segments {
            var info = stat()
            guard stat(segment.url.path, &info) == 0 else { return nil }
            // What a fork took from another file stays as it was, however much that file grows.
            let grows = segment.end == nil
            result.append(Part(segment: segment, device: info.st_dev, inode: info.st_ino, size: grows ? info.st_size : 0,
                               seconds: grows ? info.st_ctimespec.tv_sec : 0, nanos: grows ? info.st_ctimespec.tv_nsec : 0,
                               tail: grows ? Part.tail(of: segment.url, upTo: info.st_size) : nil))
        }
        return Revision(parts: result)
    }
}
