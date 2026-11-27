import Foundation

/// Reads one JSONL transcript from disk. Opens the file read-only and never writes anything.
public struct TranscriptFileReader: TranscriptReading {
    public let fileURL: URL
    public let chunkSize: Int

    public init(fileURL: URL, chunkSize: Int = LineScanner.defaultChunkSize) {
        self.fileURL = fileURL
        self.chunkSize = chunkSize
    }

    public func readMetadata(from offset: ByteOffset = 0, upTo end: ByteOffset? = nil) throws -> ReadResult<EntryMetadata> {
        let decoder = EntryDecoder()
        var result = ReadResult<EntryMetadata>(items: [], newOffset: offset, unsupported: [], skippedCount: 0)
        var scanner = LineScanner(fileURL: fileURL, chunkSize: chunkSize)
        result.newOffset = try scanner.scan(from: offset, upTo: end, skip: Self.skipForMetadata) { line in
            guard line.bytes != nil else { result.skippedCount += 1; return true }
            switch decoder.metadata(line) {
            case .decoded(let m): result.items.append(m)
            case .unsupported(let u): result.unsupported.append(u)
            }
            return true
        }
        result.peakLineBufferBytes = scanner.peakLineBufferBytes
        return result
    }

    public func readEntries(from offset: ByteOffset = 0, upTo end: ByteOffset? = nil) throws -> ReadResult<TranscriptEntry> {
        let decoder = EntryDecoder()
        var result = ReadResult<TranscriptEntry>(items: [], newOffset: offset, unsupported: [], skippedCount: 0)
        var scanner = LineScanner(fileURL: fileURL, chunkSize: chunkSize)
        result.newOffset = try scanner.scan(from: offset, upTo: end, skip: Self.skipAlways) { line in
            guard line.bytes != nil else { result.skippedCount += 1; return true }
            let entry = decoder.entry(line)
            if case .unsupported(let u) = entry { result.unsupported.append(u) }
            result.items.append(entry)
            return true
        }
        result.peakLineBufferBytes = scanner.peakLineBufferBytes
        return result
    }

    /// Full decode of the single line starting at `offset` (for rows decoded on demand around the visible range).
    public func entry(at offset: ByteOffset) throws -> TranscriptEntry? {
        var found: TranscriptEntry?
        var scanner = LineScanner(fileURL: fileURL, chunkSize: chunkSize)
        try scanner.scan(from: offset) { line in
            found = EntryDecoder().entry(line)
            return false
        }
        return found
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

    static func skipAlways(_ type: String?) -> Bool {
        type.map(KnownEntryType.skippedAlways.contains) ?? false
    }

    static func skipForMetadata(_ type: String?) -> Bool {
        type.map(KnownEntryType.skippedForMetadata.contains) ?? false
    }
}
