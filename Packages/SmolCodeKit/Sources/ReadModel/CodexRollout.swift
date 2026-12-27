import AppCore
import Foundation

/// What a Codex rollout file is, from its name and its first line (codex-facts, "Transcript files").
public struct CodexRollout: Sendable, Equatable {
    /// Where the conversation before this file is: another rollout file, up to a byte.
    public struct Base: Sendable, Equatable {
        /// The other file's own ID, the last one in its name.
        public var file: String
        public var end: ByteOffset

        /// The place as text: a side chat's branch point in the index, where Claude Code's has a line's uuid (ADR 0074).
        public var place: String { "\(file):\(end)" }

        init(file: String, end: ByteOffset) { (self.file, self.end) = (file, end) }

        init?(place: String) {
            let parts = place.split(separator: ":")
            guard parts.count == 2, let end = ByteOffset(parts[1]) else { return nil }
            self.init(file: String(parts[0]), end: end)
        }
    }

    public var threadID: String
    public var cwd: String?
    public var branch: String?
    /// A `codex exec` run, a subagent, or Codex's own reviewer: not a conversation of the user's.
    public var isAutomated: Bool
    public var parentThreadID: String?
    public var base: Base?

    /// Reads the file's first line. A subagent's file has its parent's `session_meta` after its own, so only the first counts.
    /// Nil when it isn't there yet.
    public static func read(_ url: URL) -> CodexRollout? {
        var line: Data?
        var scanner = LineScanner(fileURL: url)
        _ = try? scanner.scan(from: 0) { line = $0.bytes; return false }
        guard let line, let root = try? JSONDecoder().decode(JSONValue.self, from: line), root["type"]?.stringValue == "session_meta",
              let meta = root["payload"], let id = meta["id"]?.stringValue else { return nil }
        let source = meta["source"]
        let base = meta["history_base"]
        return CodexRollout(
            threadID: id, cwd: meta["cwd"]?.stringValue, branch: meta["git"]?["branch"]?.stringValue,
            isAutomated: source?.stringValue == "exec" || source?["subagent"] != nil || meta["parent_thread_id"]?.stringValue != nil,
            parentThreadID: meta["parent_thread_id"]?.stringValue,
            base: base?["thread_id"]?.stringValue.flatMap { file in
                base?["end_byte_offset"]?.doubleValue.map { Base(file: file, end: ByteOffset($0)) }
            })
    }

    // MARK: File names: `rollout-<local time>-<thread ID>[_<file ID>].jsonl`

    private static let prefix = "rollout-"
    private static let idLength = 36

    public static func isRollout(_ url: URL) -> Bool { url.pathExtension == "jsonl" && url.lastPathComponent.hasPrefix(prefix) }

    /// The thread a file belongs to.
    public static func threadID(of url: URL) -> String? {
        guard isRollout(url) else { return nil }
        let first = url.deletingPathExtension().lastPathComponent.split(separator: "_").first ?? ""
        let id = String(first.suffix(idLength))
        return UUID(uuidString: id) == nil ? nil : id
    }

    /// The file's own ID: its thread's, or for one a revert made, its own. They're UUIDv7, so a thread's latest file has the
    /// highest.
    public static func fileID(of url: URL) -> String { String(url.deletingPathExtension().lastPathComponent.suffix(idLength)) }

    /// When a thread was made: the time in its UUIDv7.
    public static func created(_ threadID: String) -> Date? {
        let digits = threadID.filter { $0 != "-" }
        guard digits.count == 32, digits.dropFirst(12).first == "7", let ms = UInt64(digits.prefix(12), radix: 16) else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    /// Every rollout file under a folder.
    public static func files(in folder: URL) -> [URL] {
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return all.compactMap { $0 as? URL }.filter(isRollout)
    }

    // MARK: History

    /// A stretch of a conversation: a file, and where it starts and ends in the whole. `end` nil: it's the last, and grows.
    struct Segment: Sendable, Equatable {
        var url: URL
        var start: ByteOffset
        var end: ByteOffset?
    }

    private static let cache = SegmentCache()

    /// The files that make up a conversation, first to last. A fork's file, and the one a revert makes, only point at what came
    /// before (`history_base`); read one after the other they are one transcript. A file that's missing is left out with
    /// what came before it.
    static func segments(of url: URL) -> [Segment] {
        if let known = cache[url.path] { return known }
        guard let first = read(url) else { return [Segment(url: url, start: 0, end: nil)] }  // not written yet: asked again
        var pieces: [(url: URL, length: ByteOffset?)] = [(url, nil)]
        var base = first.base
        while let b = base, pieces.count < 64, let file = find(b.file, near: url), !pieces.contains(where: { $0.url == file }) {
            pieces.insert((file, b.end), at: 0)
            base = read(file)?.base
        }
        var start: ByteOffset = 0
        let segments = pieces.map { piece in
            defer { start += piece.length ?? 0 }
            return Segment(url: piece.url, start: start, end: piece.length.map { start + $0 })
        }
        cache[url.path] = segments
        return segments
    }

    /// How much conversation comes before this file's own first line.
    public static func inheritedLength(of url: URL) -> ByteOffset { segments(of: url).last?.start ?? 0 }

    /// Where a place is in the conversation of `url`: the last byte before it, so it's in the row it comes after. Nil when the
    /// conversation doesn't have it (it went on from an earlier point, or is another one). A place its own thread had until a
    /// rewind is where the rewind cut (ADR 0059).
    static func offset(of place: Base, in url: URL) -> ByteOffset? {
        guard place.end > 0 else { return nil }
        if let segment = segments(of: url).first(where: { fileID(of: $0.url) == place.file }) {
            let offset = segment.start + place.end - 1
            guard let end = segment.end, offset >= end else { return offset }
            return threadID(of: segment.url) == threadID(of: url) ? end - 1 : nil
        }
        // A file the thread left: it was cut no later than where that file went on from.
        guard let left = find(place.file, near: url), threadID(of: left) == threadID(of: url), let base = read(left)?.base,
              CodexRollout.fileID(of: left) > base.file else { return nil }
        return offset(of: base, in: url)
    }

    /// The rollout file with this ID, in the same Codex home: beside `url`, else anywhere in its sessions, archived ones too.
    private static func find(_ id: String, near url: URL) -> URL? {
        func isIt(_ u: URL) -> Bool { isRollout(u) && fileID(of: u) == id }
        let folder = url.deletingLastPathComponent()
        let beside = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        if let hit = beside.first(where: isIt) { return hit }
        var home = folder
        while home.path != "/", !["sessions", "archived_sessions"].contains(home.lastPathComponent) { home.deleteLastPathComponent() }
        guard home.path != "/" else { return nil }
        home.deleteLastPathComponent()
        return ["sessions", "archived_sessions"].lazy.compactMap { files(in: home.appending(path: $0)).first(where: isIt) }.first
    }
}

/// Segments by path. What a file points at never changes, and the transcript makes a reader for every row it decodes.
private final class SegmentCache: @unchecked Sendable {
    private let lock = NSLock()
    private var known: [String: [CodexRollout.Segment]] = [:]
    subscript(path: String) -> [CodexRollout.Segment]? {
        get { lock.withLock { known[path] } }
        set { lock.withLock { known[path] = newValue } }
    }
}
