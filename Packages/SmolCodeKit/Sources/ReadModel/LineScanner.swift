import Foundation

/// Byte position in a session's JSONL file. JSONL is append-only in practice; see read-model.md.
public typealias ByteOffset = UInt64

/// One complete line of a JSONL file (without its `\n`).
public struct Line: Sendable {
    /// File offset of the line's first byte.
    public let offset: ByteOffset
    /// Length in bytes including the trailing `\n`.
    public let length: Int
    /// The top-level `type`, sniffed from the line's first bytes without decoding it.
    public let type: String?
    /// The line's bytes, or nil when the line was skipped (never buffered beyond the sniff prefix).
    public let bytes: Data?

    public var endOffset: ByteOffset { offset + ByteOffset(length) }
}

/// Streams complete lines from a file, starting at an offset, in fixed-size chunks.
///
/// - The file is opened read-only.
/// - A trailing line without `\n` (claude is mid-write) is never emitted; the returned offset stops
///   before it.
/// - Lines whose sniffed type is skipped are not buffered past the first `sniffLength` bytes, so a 2 MB
///   `api-request` line costs at most one chunk of memory.
public struct LineScanner: Sendable {
    public static let defaultChunkSize = 64 * 1024
    public static let sniffLength = 1024

    public let fileURL: URL
    public let chunkSize: Int

    /// Largest number of bytes held for one line during the last scan (for memory tests).
    public private(set) var peakLineBufferBytes = 0

    public init(fileURL: URL, chunkSize: Int = LineScanner.defaultChunkSize) {
        self.fileURL = fileURL
        self.chunkSize = chunkSize
    }

    /// Scans complete lines in `[start, end)` (to EOF when `end` is nil). `body` returns false to stop early.
    /// Returns the offset just past the last complete line that was handed to `body`.
    @discardableResult
    public mutating func scan(
        from start: ByteOffset,
        upTo end: ByteOffset? = nil,
        skip: (String?) -> Bool = { _ in false },
        body: (Line) throws -> Bool
    ) throws -> ByteOffset {
        let handle = try FileHandle(forReadingFrom: fileURL)  // O_RDONLY
        defer { try? handle.close() }
        try handle.seek(toOffset: start)

        var pending = Data()
        var sniffed = false
        var skipping: String?? = nil
        var lineStart = start
        var consumed = start
        var position = start
        peakLineBufferBytes = 0

        while true {
            var want = chunkSize
            if let end {
                guard position < end else { break }
                want = Int(min(UInt64(chunkSize), end - position))
            }
            // Each chunk in its own autorelease pool: Foundation reads and decoding autorelease objects, and
            // without a drain they pile up for the whole scan (measured: +38 MB on a 34 MB transcript).
            let more = try autoreleasepool { () throws -> Bool in
            guard let chunk = try handle.read(upToCount: want), !chunk.isEmpty else { return false }
            let chunkStart = position
            position += UInt64(chunk.count)

            var keepGoing = true
            try chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                let base = raw.baseAddress!
                var i = 0
                let n = raw.count
                while i < n, keepGoing {
                    if let hit = memchr(base + i, 0x0A, n - i) {
                        let nl = base.distance(to: hit)
                        let lineEnd = chunkStart + UInt64(nl + 1)
                        let line: Line
                        if let skippedType = skipping {
                            line = Line(offset: lineStart, length: Int(lineEnd - lineStart), type: skippedType, bytes: nil)
                        } else {
                            pending.append(UnsafeRawBufferPointer(rebasing: raw[i..<nl]).bindMemory(to: UInt8.self))
                            peakLineBufferBytes = max(peakLineBufferBytes, pending.count)
                            let type = LineSniffer.topLevelType(pending)
                            line = Line(offset: lineStart, length: Int(lineEnd - lineStart), type: type,
                                        bytes: skip(type) ? nil : pending)
                        }
                        if line.length > 1 { keepGoing = try body(line) }
                        consumed = lineEnd
                        pending = Data()
                        sniffed = false
                        skipping = nil
                        lineStart = lineEnd
                        i = nl + 1
                    } else {
                        if skipping == nil {
                            pending.append(UnsafeRawBufferPointer(rebasing: raw[i..<n]).bindMemory(to: UInt8.self))
                            peakLineBufferBytes = max(peakLineBufferBytes, pending.count)
                            if !sniffed, pending.count >= Self.sniffLength {
                                sniffed = true
                                let type = LineSniffer.topLevelType(pending)
                                if skip(type) {
                                    skipping = .some(type)
                                    pending = Data()
                                }
                            }
                        }
                        i = n
                    }
                }
            }
            return keepGoing
            }
            if !more { break }
        }
        return consumed
    }
}

/// Finds a line's top-level `"type"` value by scanning its first bytes, without building a JSON tree.
public enum LineSniffer {
    /// An `attachment` line holding a queued message: `attachment` lines are skipped unread, but this one can be the user's
    /// (cli-facts, "Messages sent during a turn").
    static let queuedMessage = "attachment/queued_command"
    private static let queuedMark = Data(#""attachment":{"type":"queued_command""#.utf8)

    public static func topLevelType(_ data: Data, limit: Int = LineScanner.sniffLength) -> String? {
        let type = sniff(data, limit: limit)
        return type == "attachment" && data.prefix(limit).range(of: queuedMark) != nil ? queuedMessage : type
    }

    private static func sniff(_ data: Data, limit: Int) -> String? {
        data.withUnsafeBytes { raw -> String? in
            let bytes = raw.bindMemory(to: UInt8.self)
            let n = min(bytes.count, limit)
            var depth = 0
            var i = 0
            // Reads a JSON string starting at the opening quote; returns its raw bytes range and the index after it.
            func readString(_ start: Int) -> (Range<Int>, Int)? {
                var j = start + 1
                while j < n {
                    switch bytes[j] {
                    case UInt8(ascii: "\\"): j += 2
                    case UInt8(ascii: "\""): return (start + 1 ..< j, j + 1)
                    default: j += 1
                    }
                }
                return nil
            }
            func skipSpace(_ k: Int) -> Int {
                var k = k
                while k < n, bytes[k] == 0x20 || bytes[k] == 0x09 || bytes[k] == 0x0D { k += 1 }
                return k
            }
            while i < n {
                let b = bytes[i]
                switch b {
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1; i += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1; i += 1
                case UInt8(ascii: "\""):
                    guard let (range, after) = readString(i) else { return nil }
                    i = after
                    guard depth == 1, range.count == 4,
                          bytes[range.lowerBound] == UInt8(ascii: "t"), bytes[range.lowerBound + 1] == UInt8(ascii: "y"),
                          bytes[range.lowerBound + 2] == UInt8(ascii: "p"), bytes[range.lowerBound + 3] == UInt8(ascii: "e")
                    else { continue }
                    var k = skipSpace(i)
                    guard k < n, bytes[k] == UInt8(ascii: ":") else { continue }
                    k = skipSpace(k + 1)
                    guard k < n, bytes[k] == UInt8(ascii: "\""), let (value, _) = readString(k) else { return nil }
                    return String(decoding: UnsafeBufferPointer(rebasing: bytes[value]), as: UTF8.self)
                default: i += 1
                }
            }
            return nil
        }
    }
}
