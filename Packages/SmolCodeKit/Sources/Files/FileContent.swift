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

    /// The file's modification date, to tell whether an open file changed on disk.
    public static func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
