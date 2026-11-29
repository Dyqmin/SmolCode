import AppCore
import Foundation

/// The files a Session changed, assembled from its `Edit` / `MultiEdit` / `Write` tool calls (requirements:
/// "the diff as a primary output"). Read-only and deterministic, like the Catch-up card.
///
/// An `Edit` only knows the replaced snippet, not where it sits in the file, so diffs have no line numbers.
/// A `Write` doesn't record what the file held before; it shows as the full new content.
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
    /// The snippets the lines came from (for highlighting): the edit's old and new strings, or the
    /// written content as `new`.
    public var oldText: String = ""
    public var newText: String = ""
    /// Where the snippet sits in the file now (1-based), set by `FileChanges.numbered`; nil when the file no
    /// longer contains it (ADR 0071).
    public var startLine: Int?
    public var id: String { toolUseID + "#" + String(offset) }
}

public struct DiffLine: Sendable, Equatable {
    public enum Kind: Sendable { case context, added, removed }
    public var kind: Kind
    public var text: String
    /// The line's index in the old snippet (removed lines) or the new one (added and context lines), so a
    /// highlighter can color the whole snippets and map them back.
    public var index: Int = 0
    /// Line numbers in the file before and after the edit (ADR 0071), when the snippet was found.
    public var oldNumber: Int?
    public var newNumber: Int?

    public init(kind: Kind, text: String, index: Int = 0) {
        self.kind = kind
        self.text = text
        self.index = index
    }

    public static func == (a: DiffLine, b: DiffLine) -> Bool { a.kind == b.kind && a.text == b.text }
}

public enum FileChanges {
    static let editTools: Set<String> = ["Edit", "MultiEdit", "Write"]
    public static var editToolNames: Set<String> { editTools }

    /// Reads a transcript's changes. Metadata first (cheap), then a full decode of only the lines that
    /// carry an edit tool call.
    public static func read(_ reader: TranscriptFileReader, upTo end: ByteOffset? = nil) throws -> [FileChange] {
        var editLines: [ByteOffset] = []
        var failedIDs = Set<String>()
        _ = try reader.forEachMetadata(upTo: end) { m in
            guard !m.isSidechain else { return }
            if m.type == "assistant", m.blocks.contains(where: { $0.toolName.map(editTools.contains) == true }) {
                editLines.append(m.offset)
            }
            for b in m.blocks where b.type == "tool_result" && b.isError {
                if let id = b.toolUseID { failedIDs.insert(id) }
            }
        }
        var order: [String] = []
        var byPath: [String: [FileEdit]] = [:]
        // One sequential pass over just those lines (a per-line `entry(at:)` allocates a 64 KB chunk each
        // time; thousands of them filled malloc's large-allocation cache, step 33).
        try reader.forEachEntry(at: editLines) { entry in
            guard case .assistant(let m, let blocks) = entry else { return }
            for case .toolUse(let id, let name, let input) in blocks where editTools.contains(name) {
                for (path, edit) in edits(name: name, id: id, input: input, offset: m.offset, failed: failedIDs.contains(id)) {
                    if byPath[path] == nil { order.append(path) }
                    byPath[path, default: []].append(edit)
                }
            }
        }
        return order.map { FileChange(path: $0, edits: byPath[$0] ?? []) }
    }

    /// Numbers each edit's lines from the files' current content (ADR 0071). `content` reads a file (nil when
    /// it's gone). An edit is numbered from the first place its new snippet appears; a `Write` from line 1.
    public static func numbered(_ changes: [FileChange], content: (String) -> String?) -> [FileChange] {
        changes.map { change in
            guard let text = content(change.path) else { return change }
            var change = change
            for i in change.edits.indices where !change.edits[i].failed {
                let edit = change.edits[i]
                let start: Int?
                if edit.kind == .write {
                    start = 1
                } else if !edit.newText.isEmpty, let range = text.range(of: edit.newText) {
                    start = text[..<range.lowerBound].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
                } else {
                    start = nil
                }
                guard let start else { continue }
                change.edits[i].startLine = start
                var old = start, new = start
                for j in change.edits[i].lines.indices {
                    switch change.edits[i].lines[j].kind {
                    case .removed: change.edits[i].lines[j].oldNumber = old; old += 1
                    case .added: change.edits[i].lines[j].newNumber = new; new += 1
                    case .context:
                        change.edits[i].lines[j].oldNumber = old
                        change.edits[i].lines[j].newNumber = new
                        old += 1; new += 1
                    }
                }
            }
            return change
        }
    }

    static func edits(name: String, id: String, input: JSONValue, offset: ByteOffset, failed: Bool) -> [(String, FileEdit)] {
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
            let lines = LineDiff.split(content).enumerated().map { DiffLine(kind: .added, text: $0.element, index: $0.offset) }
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
                out.append(DiffLine(kind: .removed, text: a[i], index: i)); i += 1
            } else if j < b.count, inserted.contains(j) {
                out.append(DiffLine(kind: .added, text: b[j], index: j)); j += 1
            } else if i < a.count, j < b.count {
                out.append(DiffLine(kind: .context, text: b[j], index: j)); i += 1; j += 1
            } else if i < a.count {
                out.append(DiffLine(kind: .removed, text: a[i], index: i)); i += 1
            } else {
                out.append(DiffLine(kind: .added, text: b[j], index: j)); j += 1
            }
        }
        return out
    }
}
