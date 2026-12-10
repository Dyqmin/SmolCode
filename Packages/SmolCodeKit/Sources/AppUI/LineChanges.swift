import Foundation
import Git
import ReadModel

/// How a shown file differs from what the Files panel compares it with (ADR 0145): the Session's edits, or `HEAD`.
/// Lines are 0-based lines of the file as it is now. The code view washes the added lines and shows the removed ones
/// between them, where they were.
struct LineChanges: Sendable, Equatable {
    /// New or changed lines.
    var added = IndexSet()
    /// Lines that are gone, by the line they sat before (a key past the last line: after it).
    var removed: [Int: [String]] = [:]
    /// The Session's edits not found in the file now (changed again since, or an edit that only deleted text).
    var unplaced = 0

    var isEmpty: Bool { added.isEmpty && removed.isEmpty }
    var addedCount: Int { added.count }
    var removedCount: Int { removed.values.reduce(0) { $0 + $1.count } }

    /// Where each change starts, in order: a run of added lines, or removed lines (with the lines added in their
    /// place, if any).
    var starts: [Int] {
        var starts = Set(removed.keys)
        for range in added.rangeView { starts.insert(range.lowerBound) }
        return starts.sorted()
    }

    /// Lines in `text`, a last one without a line break included (as git counts them).
    static func lineCount(of text: String) -> Int {
        var lines = 0
        var last: UInt8?
        for byte in text.utf8 {
            if byte == 0x0A { lines += 1 }
            last = byte
        }
        return lines + (last.map { $0 == 0x0A ? 0 : 1 } ?? 0)
    }

    /// Every line of a new file.
    static func allAdded(lines: Int) -> LineChanges {
        LineChanges(added: IndexSet(integersIn: 0..<max(0, lines)))
    }

    /// From `git diff -U0`'s hunks: a hunk's removed lines sit before its added ones (or after line `newStart` when
    /// it adds none).
    init(hunks: [DiffHunk]) {
        for hunk in hunks {
            if hunk.newCount > 0 { added.insert(integersIn: (hunk.newStart - 1)..<(hunk.newStart - 1 + hunk.newCount)) }
            if !hunk.removed.isEmpty {
                removed[hunk.newCount > 0 ? hunk.newStart - 1 : hunk.newStart, default: []] += hunk.removed
            }
        }
    }

    init(added: IndexSet = IndexSet(), removed: [Int: [String]] = [:], unplaced: Int = 0) {
        self.added = added
        self.removed = removed
        self.unplaced = unplaced
    }

    /// The Session's edits to a file, placed in its text now: each edit where its new text is (every place for
    /// Replace All), diffed as whole lines (the edit's snippet widened to the lines it sits in, so a changed word
    /// shows its whole old line). A Write makes every line new: what the file held before isn't in the transcript.
    init(session change: FileChange, text: String) {
        var (added, removed, unplaced) = (IndexSet(), [Int: [String]](), 0)
        // A file with CRLF line breaks may hold an edit's `\n`s as `\r\n`.
        let crlf = text.utf8.contains(0x0D)
        var text = text
        // Over the text's UTF-8 in place (`memmem`): a third of `NSString`'s search time on a large file.
        text.withUTF8 { bytes in
            var lineStarts = [0]
            for i in bytes.indices where bytes[i] == 0x0A { lineStarts.append(i + 1) }
            let lineCount = lineStarts.count - (lineStarts.last == bytes.count ? 1 : 0)
            func line(at offset: Int) -> Int {
                var (low, high) = (0, lineStarts.count - 1)
                while low < high {
                    let mid = (low + high + 1) / 2
                    if lineStarts[mid] <= offset { low = mid } else { high = mid - 1 }
                }
                return low
            }
            func string(_ range: Range<Int>) -> String {
                String(decoding: UnsafeBufferPointer(rebasing: bytes[range]), as: UTF8.self)
            }
            for edit in change.edits where !edit.failed {
                if edit.kind == .write {
                    added.insert(integersIn: 0..<lineCount)
                    continue
                }
                func find(_ needle: String) -> [Range<Int>] {
                    var needle = needle
                    return needle.withUTF8 { needle in
                        guard let hay = bytes.baseAddress, let key = needle.baseAddress, needle.count > 0 else { return [] }
                        var found: [Range<Int>] = []
                        var from = 0
                        while from + needle.count <= bytes.count,
                              let match = memmem(hay + from, bytes.count - from, key, needle.count) {
                            let start = hay.distance(to: match.assumingMemoryBound(to: UInt8.self))
                            found.append(start..<(start + needle.count))
                            guard edit.replaceAll else { break }
                            from = start + needle.count
                        }
                        return found
                    }
                }
                var found = find(edit.newText)
                if found.isEmpty, crlf, edit.newText.contains("\n") {
                    found = find(edit.newText.replacingOccurrences(of: "\n", with: "\r\n"))
                }
                guard !found.isEmpty else { unplaced += 1; continue }
                for range in found {
                    let first = line(at: range.lowerBound)
                    // The rest of the lines the snippet starts and ends in.
                    let before = string(lineStarts[first]..<range.lowerBound)
                    var after = string(range.upperBound..<(bytes[range.upperBound...].firstIndex(of: 0x0A) ?? bytes.count))
                    if after.hasSuffix("\r") { after.removeLast() }
                    var new = first
                    var gone: [String] = []
                    func flush() {
                        guard !gone.isEmpty else { return }
                        removed[new, default: []] += gone
                        gone = []
                    }
                    // The edit's own text (`\n`), so a line differs only by what's on it.
                    for diffLine in LineDiff.lines(old: before + edit.oldText + after, new: before + edit.newText + after) {
                        switch diffLine.kind {
                        case .removed: gone.append(diffLine.text)
                        case .added: flush(); added.insert(new); new += 1
                        case .context: flush(); new += 1
                        }
                    }
                    flush()
                }
            }
        }
        self.init(added: added, removed: removed, unplaced: unplaced)
    }
}
