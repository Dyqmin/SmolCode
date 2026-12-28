import AppCore
import Foundation

/// The files a Session changed, assembled from its `Edit` / `MultiEdit` / `Write` tool calls (requirements:
/// "the diff as a primary output"). Read-only and deterministic.
///
/// An `Edit` only knows the replaced snippet, not where it sits in the file: the Files panel finds its new text in
/// the file (ADR 0145). A `Write` doesn't record what the file held before; it shows as the full new content.
public struct FileChange: Sendable, Equatable, Identifiable {
    public var path: String
    public var edits: [FileEdit]
    public var id: String { path }

    public var added: Int { edits.filter { !$0.failed }.reduce(0) { $0 + $1.lines.filter { $0.kind == .added }.count } }
    public var removed: Int { edits.filter { !$0.failed }.reduce(0) { $0 + $1.lines.filter { $0.kind == .removed }.count } }
}

/// One tool call's change to a file.
public struct FileEdit: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case edit, write }
    public var kind: Kind
    /// Offset of the assistant line with the tool call: jumping to the transcript uses it.
    public var offset: ByteOffset
    public var toolUseID: String
    public var replaceAll: Bool
    /// The tool result was an error: the change didn't happen.
    public var failed: Bool
    public var lines: [DiffLine]
    /// The snippets the lines came from: the edit's old and new strings, or the written content as `new`.
    public var oldText: String = ""
    public var newText: String = ""
    public var id: String { toolUseID + "#" + String(offset) }
}

public struct DiffLine: Sendable, Equatable {
    public enum Kind: Sendable { case context, added, removed }
    public var kind: Kind
    public var text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public enum FileChanges {
    static let editTools: Set<String> = ["Edit", "MultiEdit", "Write"]
    public static var editToolNames: Set<String> { editTools }

    /// Where a transcript's edits are, noted from its metadata (cheap) by whoever reads it: the outline of the open
    /// transcript has them already.
    public struct Lines: Sendable, Equatable {
        /// The lines that carry an edit tool call.
        public private(set) var offsets: [ByteOffset] = []
        /// The tool calls that failed.
        public private(set) var failed = Set<String>()

        public init() {}

        public mutating func note(_ m: EntryMetadata) {
            guard !m.isSidechain else { return }
            if m.type == "assistant", m.blocks.contains(where: { $0.toolName.map(editTools.contains) == true }) {
                offsets.append(m.offset)
            }
            for b in m.blocks where b.type == "tool_result" && b.isError {
                if let id = b.toolUseID { failed.insert(id) }
            }
        }
    }

    /// Reads a transcript's changes: the whole file's metadata, then its edits.
    public static func read(_ reader: TranscriptFileReader, upTo end: ByteOffset? = nil) throws -> [FileChange] {
        var lines = Lines()
        _ = try reader.forEachMetadata(upTo: end) { lines.note($0) }
        return try read(reader, lines)
    }

    /// Decodes only the lines that carry an edit.
    public static func read(_ reader: TranscriptFileReader, _ lines: Lines) throws -> [FileChange] {
        var order: [String] = []
        var byPath: [String: [FileEdit]] = [:]
        // One sequential pass over just those lines (a per-line `entry(at:)` allocates a 64 KB chunk each
        // time; thousands of them filled malloc's large-allocation cache, step 33).
        try reader.forEachEntry(at: lines.offsets) { entry in
            guard case .assistant(let m, let blocks) = entry else { return }
            for case .toolUse(let id, let name, let input) in blocks where editTools.contains(name) {
                for (path, edit) in edits(name: name, id: id, input: input, offset: m.offset, failed: lines.failed.contains(id)) {
                    if byPath[path] == nil { order.append(path) }
                    byPath[path, default: []].append(edit)
                }
            }
        }
        return order.map { FileChange(path: $0, edits: byPath[$0] ?? []) }
    }

    public static func edits(name: String, id: String, input: JSONValue, offset: ByteOffset, failed: Bool) -> [(String, FileEdit)] {
        guard let path = input["file_path"]?.stringValue else { return [] }
        func edit(_ old: String, _ new: String, all: Bool) -> FileEdit {
            FileEdit(kind: .edit, offset: offset, toolUseID: id, replaceAll: all, failed: failed,
                     lines: LineDiff.lines(old: old, new: new), oldText: old, newText: new)
        }
        switch name {
        case "Edit":
            guard let old = input["old_string"]?.stringValue, let new = input["new_string"]?.stringValue else { return [] }
            return [(path, edit(old, new, all: input["replace_all"]?.boolValue ?? false))]
        case "MultiEdit":
            return (input["edits"]?.arrayValue ?? []).compactMap { e in
                guard let old = e["old_string"]?.stringValue, let new = e["new_string"]?.stringValue else { return nil }
                return (path, edit(old, new, all: e["replace_all"]?.boolValue ?? false))
            }
        case "Write":
            guard let content = input["content"]?.stringValue else { return [] }
            let lines = LineDiff.split(content).map { DiffLine(kind: .added, text: $0) }
            return [(path, FileEdit(kind: .write, offset: offset, toolUseID: id, replaceAll: false, failed: failed,
                                    lines: lines, newText: content))]
        default:
            return []
        }
    }
}

/// A line diff of two snippets (longest common subsequence via `CollectionDifference`): unchanged lines are
/// context, the rest removed or added, in reading order.
public enum LineDiff {
    public static func split(_ s: String) -> [String] {
        var lines = s.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    public static func lines(old: String, new: String) -> [DiffLine] {
        let a = split(old), b = split(new)
        let diff = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let o, _, _): removed.insert(o)
            case .insert(let o, _, _): inserted.insert(o)
            }
        }
        var out: [DiffLine] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) {
                out.append(DiffLine(kind: .removed, text: a[i])); i += 1
            } else if j < b.count, inserted.contains(j) {
                out.append(DiffLine(kind: .added, text: b[j])); j += 1
            } else if i < a.count, j < b.count {
                out.append(DiffLine(kind: .context, text: b[j])); i += 1; j += 1
            } else if i < a.count {
                out.append(DiffLine(kind: .removed, text: a[i])); i += 1
            } else {
                out.append(DiffLine(kind: .added, text: b[j])); j += 1
            }
        }
        return out
    }
}
