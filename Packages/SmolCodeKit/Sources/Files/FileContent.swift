import Foundation

/// A file read for the viewer (ADR 0112): text up to `limit` bytes, or why it isn't shown.
public enum FileContent: Sendable, Equatable {
    case text(String)
    case binary
    case tooLarge(bytes: Int)
    case unreadable(String)

    /// Larger files get a note and "Open in Default App".
    public static let limit = 1_000_000

    /// Reads `url`. A NUL byte in the first 8 KB means binary; text that isn't valid UTF-8 is decoded with
    /// replacement characters rather than refused.
    public static func read(_ url: URL, limit: Int = limit) -> FileContent {
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= limit else { return .tooLarge(bytes: size) }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            if data.prefix(8192).contains(0) { return .binary }
            return .text(String(decoding: data, as: UTF8.self))
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }

    /// A file's content and the date that goes with it.
    public struct Snapshot: Sendable, Equatable {
        public var content: FileContent
        public var modified: Date?
        public init(content: FileContent, modified: Date?) {
            self.content = content
            self.modified = modified
        }
    }

    /// Reads `url` again when it was written meanwhile. One that never holds still gets the date from before it was read, never a newer one: with
    /// that its text would pass for the file's, and wouldn't be read again.
    public static func snapshot(_ url: URL, read: (URL) -> FileContent = { FileContent.read($0) }) -> Snapshot {
        var before = modified(url)
        for attempt in 1... {
            let content = read(url), after = modified(url)
            if after == before || attempt == 3 { return Snapshot(content: content, modified: before) }
            before = after
        }
        preconditionFailure("the loop above returns")
    }

    /// How many lines a text file has (a last line without a line break counts), for a new file's `+N` (ADR 0145);
    /// nil for a binary, unreadable or larger file than `limit`.
    public static func lineCount(_ url: URL, limit: Int = limit) -> Int? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.prefix(8192).contains(0) else { return nil }
        var lines = 0
        for byte in data where byte == 0x0A { lines += 1 }
        return lines + (data.last.map { $0 == 0x0A ? 0 : 1 } ?? 0)
    }

    /// The file's modification date, to tell whether an open file changed on disk.
    public static func modified(_ url: URL) -> Date? {
        var url = url
        url.removeAllCachedResourceValues()  // a URL keeps the first answer for a while
        return try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
