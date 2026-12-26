import Foundation

/// Reads one JSONL transcript from disk, Claude Code's or Codex's (`TranscriptFormat`). Opens the file read-only and never
/// writes anything.
public struct TranscriptFileReader: TranscriptReading {
    public let fileURL: URL
    public let chunkSize: Int
    public let format: TranscriptFormat

    public init(fileURL: URL, chunkSize: Int = LineScanner.defaultChunkSize) {
        self.fileURL = fileURL
        format = .of(fileURL)
        self.chunkSize = chunkSize
    }

    public func readMetadata(from offset: ByteOffset = 0, upTo end: ByteOffset? = nil) throws -> ReadResult<EntryMetadata> {
        try readMetadata(from: offset, upTo: end, stopAfter: { _ in false })
    }

    /// Metadata decode that stops after the first entry for which `stopAfter` returns true.
    public func readMetadata(
        from offset: ByteOffset, upTo end: ByteOffset?, stopAfter: (EntryMetadata) -> Bool
    ) throws -> ReadResult<EntryMetadata> {
        let decoder = LineDecoder(format)
        var result = ReadResult<EntryMetadata>(items: [], newOffset: offset, unsupported: [], skippedCount: 0)
        var scanner = LineScanner(fileURL: fileURL, chunkSize: chunkSize)
        result.newOffset = try scanner.scan(from: offset, upTo: end, skip: skipForMetadata) { line in
            guard line.bytes != nil else { result.skippedCount += 1; return true }
            switch decoder.metadata(line) {
            case .decoded(let entries):
                result.items += entries
                return !entries.contains(where: stopAfter)
            case .unsupported(let u): result.unsupported.append(u)
            }
            return true
        }
        result.peakLineBufferBytes = scanner.peakLineBufferBytes
        return result
    }

    public func readEntries(from offset: ByteOffset = 0, upTo end: ByteOffset? = nil) throws -> ReadResult<TranscriptEntry> {
        let decoder = LineDecoder(format)
        var result = ReadResult<TranscriptEntry>(items: [], newOffset: offset, unsupported: [], skippedCount: 0)
        var scanner = LineScanner(fileURL: fileURL, chunkSize: chunkSize)
        result.newOffset = try scanner.scan(from: offset, upTo: end, skip: skipAlways) { line in
            guard line.bytes != nil else { result.skippedCount += 1; return true }
            let entry = decoder.entry(line)
            if case .unsupported(let u) = entry { result.unsupported.append(u) }
            result.items.append(entry)
            return true
        }
        result.peakLineBufferBytes = scanner.peakLineBufferBytes
        return result
    }

    /// Streaming metadata decode: `body` sees each entry and nothing is accumulated, so memory stays flat
    /// for any file size. Returns the offset past the last complete line.
    @discardableResult
    public func forEachMetadata(
        from offset: ByteOffset = 0, upTo end: ByteOffset? = nil,
        _ body: (EntryMetadata) throws -> Void, unsupported: (UnsupportedLine) -> Void = { _ in }
    ) throws -> ByteOffset {
        let decoder = LineDecoder(format)
        var scanner = LineScanner(fileURL: fileURL, chunkSize: chunkSize)
        return try scanner.scan(from: offset, upTo: end, skip: skipForMetadata) { line in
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
        let decoder = LineDecoder(format)
        var scanner = LineScanner(fileURL: fileURL, chunkSize: chunkSize)
        return try scanner.scan(from: offset, upTo: end, skip: skipForMetadata) { line in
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
        guard size > maxBytes else { return try readMetadata(from: 0) }
        var start = size - maxBytes
        // Align to the start of a line: unless the byte before `start` is a newline, drop the first line.
        let handle = try FileHandle(forReadingFrom: fileURL)
        try handle.seek(toOffset: start - 1)
        let previous = try handle.read(upToCount: 1)
        try handle.close()
        if previous?.first != 0x0A {
            var scanner = LineScanner(fileURL: fileURL, chunkSize: chunkSize)
            var lineEnd: ByteOffset?
            // Skip everything in the first (partial) line without buffering it.
            try scanner.scan(from: start, skip: { _ in true }) { line in lineEnd = line.endOffset; return false }
            guard let lineEnd else { return ReadResult(items: [], newOffset: size, unsupported: [], skippedCount: 0) }
            start = lineEnd
        }
        return try readMetadata(from: start)
    }

    /// Full decode of the single line starting at `offset` (for rows decoded on demand around the visible range).
    public func entry(at offset: ByteOffset) throws -> TranscriptEntry? {
        var found: TranscriptEntry?
        var scanner = LineScanner(fileURL: fileURL, chunkSize: chunkSize)
        try scanner.scan(from: offset) { line in
            found = LineDecoder(format).entry(line)
            return false
        }
        return found
    }

    /// The tool results in the line at `offset`. Codex writes a call and its result as one line, so there the line's
    /// `entry(at:)` is the call; Claude Code's results have a line of their own.
    public func resultEntry(at offset: ByteOffset) throws -> TranscriptEntry? {
        guard format == .codex else { return try entry(at: offset) }
        var found: TranscriptEntry?
        var scanner = LineScanner(fileURL: fileURL, chunkSize: chunkSize)
        try scanner.scan(from: offset) { line in
            found = CodexDecoder().result(line)
            return false
        }
        return found
    }

    /// Full decode of the lines starting at `offsets`, in one sequential pass with one buffer (many
    /// `entry(at:)` calls would each allocate a chunk). `body` sees them in file order.
    public func forEachEntry(at offsets: [ByteOffset], _ body: (TranscriptEntry) throws -> Void) throws {
        guard let first = offsets.min(), let last = offsets.max() else { return }
        let wanted = Set(offsets)
        let decoder = LineDecoder(format)
        var scanner = LineScanner(fileURL: fileURL, chunkSize: chunkSize)
        try scanner.scan(from: first, skip: skipAlways) { line in
            if wanted.contains(line.offset) { try body(decoder.entry(line)) }
            return line.offset < last
        }
    }

    /// The raw bytes of the line starting at `offset` (the debug view's "unsupported" rows).
    public func rawLine(at offset: ByteOffset) throws -> Data? {
        var found: Data?
        var scanner = LineScanner(fileURL: fileURL, chunkSize: chunkSize)
        try scanner.scan(from: offset) { line in
            found = line.bytes
            return false
        }
        return found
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

    init(_ format: TranscriptFormat) {
        self = switch format {
        case .claudeCode: .claudeCode(EntryDecoder())
        case .codex: .codex(CodexDecoder())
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
