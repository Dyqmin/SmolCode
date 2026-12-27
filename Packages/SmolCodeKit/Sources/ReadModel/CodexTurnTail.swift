import AppCore
import Foundation

/// Whether the latest turn in a Codex file is still open, read from the file's end and then only from what's added.
///
/// The latest start or end line decides, whatever turn it's of: a review's end comes after its reviewer's lines, whose own turn never
/// gets one. A command that outlives its turn writes no such line.
public struct CodexTurnTail: Sendable, Equatable {
    /// When the latest turn started; nil: it ended, or there is none.
    public private(set) var openSince: Date?
    /// How far the file is read; nil: not yet.
    private(set) var offset: ByteOffset?

    public init() {}

    /// Reads what's new in the file. The first time that's from its end back to the latest start or end.
    public mutating func read(_ file: URL) {
        if let offset {
            var scanner = LineScanner(fileURL: file), open = openSince
            let end = try? scanner.scan(from: offset, skip: { $0 != "event_msg" }) { line in
                if let change = line.bytes.flatMap(Self.change) { open = change }
                return true
            }
            (openSince, self.offset) = (open, end ?? offset)
        } else {
            try? readBack(file)
        }
    }

    private mutating func readBack(_ file: URL, chunkSize: UInt64 = 256 * 1024) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var position = try handle.seekToEnd()
        // The bytes after `position` that aren't a whole line yet.
        var rest = Data()
        var end: ByteOffset?
        while position > 0 {
            let found: Date?? = try autoreleasepool {
                let start = position - min(position, chunkSize)
                try handle.seek(toOffset: start)
                var data = try handle.read(upToCount: Int(position - start)) ?? Data()
                data.append(rest)
                position = start
                if end == nil {
                    guard let newline = data.lastIndex(of: 0x0A) else { rest = data; return nil }
                    end = start + ByteOffset(newline + 1)  // a line still being written is read later
                    data = Data(data[...newline])
                }
                var lines = data[...]
                if start > 0 {
                    guard let newline = data.firstIndex(of: 0x0A) else { rest = data; return nil }
                    rest = Data(data[...newline])
                    lines = data[(newline + 1)...]
                }
                for line in lines.split(separator: 0x0A).reversed() {
                    if let change = Self.change(Data(line)) { return .some(change) }
                }
                return nil
            }
            if let found { openSince = found; break }
        }
        offset = end ?? 0
    }

    private static let marks = ["\"task_started\"", "\"task_complete\"", "\"turn_aborted\"", "\"EnteredReviewMode\""].map { Data($0.utf8) }

    /// What a line does to the turn: its start, `.some(nil)` for an end, nil for any other line.
    private static func change(_ line: Data) -> Date?? {
        guard LineSniffer.topLevelType(line) == "event_msg", marks.contains(where: { line.range(of: $0) != nil }),
              let root = try? JSONDecoder().decode(JSONValue.self, from: line), let payload = root["payload"] else { return nil }
        switch payload["type"]?.stringValue {
        case "task_complete", "turn_aborted": return .some(nil)
        case "task_started": break
        case "item_completed" where payload["item"]?["type"]?.stringValue == "EnteredReviewMode": break
        default: return nil
        }
        let time = root["timestamp"]?.stringValue.flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
        return .some(time ?? .distantFuture)
    }
}
