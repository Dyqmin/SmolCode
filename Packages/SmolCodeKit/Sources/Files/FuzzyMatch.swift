import Foundation

/// The Files panel's filter (ADR 0112): the query's letters must appear in the path in order. Matches at the
/// start of a word (after `/`, `.`, `-`, `_`, a space, or a lower-to-upper case change), in a row, and in the
/// file name rank higher; shorter paths win ties.
public enum FuzzyMatch {
    public struct Result: Sendable, Equatable {
        public var path: String
        public var score: Int
        /// UTF-16 offsets of the matched characters in `path` (for bolding them).
        public var matched: [Int]
    }

    /// The best `limit` matches for `query` in `paths`, best first. An empty query matches nothing.
    public static func filter(_ paths: [String], query: String, limit: Int = 200) -> [Result] {
        let needle = Array(query.lowercased().filter { !$0.isWhitespace }.utf16)
        guard !needle.isEmpty else { return [] }
        var results: [Result] = []
        for path in paths {
            if let r = match(path, needle: needle) { results.append(r) }
        }
        results.sort { a, b in a.score != b.score ? a.score > b.score : (a.path.utf16.count, a.path) < (b.path.utf16.count, b.path) }
        return Array(results.prefix(limit))
    }

    public static func match(_ path: String, query: String) -> Result? {
        match(path, needle: Array(query.lowercased().filter { !$0.isWhitespace }.utf16))
    }

    static func match(_ path: String, needle: [UInt16]) -> Result? {
        let hay = Array(path.utf16)
        guard needle.count <= hay.count else { return nil }
        let lower = Array(path.lowercased().utf16)
        guard lower.count == hay.count else { return nil }  // lowercasing changed lengths (rare scripts): skip
        let nameStart = (hay.lastIndex(of: 0x2F) ?? -1) + 1  // after the last "/"

        // Quick reject: every needle unit must occur in order.
        var j = 0
        for unit in lower where j < needle.count && unit == needle[j] { j += 1 }
        guard j == needle.count else { return nil }

        // Prefer matching inside the file name: match the needle's tail backwards from the end, as far as it goes,
        // then the rest forwards. Simple and stable; good enough for file paths.
        var matched = [Int](repeating: -1, count: needle.count)
        var k = needle.count - 1
        var i = hay.count - 1
        while k >= 0, i >= nameStart {
            if lower[i] == needle[k] { matched[k] = i; k -= 1 }
            i -= 1
        }
        if k >= 0 {
            var position = 0
            for n in 0...k {
                while position < nameStart, lower[position] != needle[n] { position += 1 }
                if position >= nameStart { break }
                matched[n] = position
                position += 1
            }
        }
        if matched.contains(-1) {
            // The split didn't work out: match left to right (the quick check proved it can).
            var position = 0
            for n in needle.indices {
                while lower[position] != needle[n] { position += 1 }
                matched[n] = position
                position += 1
            }
        }

        var score = 0
        for (n, at) in matched.enumerated() {
            score += 1
            if at >= nameStart { score += 2 }
            if isWordStart(hay, at) { score += 6 }
            if n > 0, matched[n - 1] == at - 1 { score += 4 }
        }
        if matched.first == nameStart { score += 6 }
        // The query is the whole file name, extension aside ("button" for Button.tsx).
        let name = lower[nameStart...]
        let stem = name.firstIndex(of: 0x2E).map { name[..<$0] } ?? name
        if Array(stem) == needle { score += 8 }
        return Result(path: path, score: score, matched: matched)
    }

    private static func isWordStart(_ s: [UInt16], _ i: Int) -> Bool {
        guard i > 0 else { return true }
        let previous = s[i - 1]
        if [0x2F, 0x2E, 0x2D, 0x5F, 0x20].contains(previous) { return true }  // / . - _ space
        let isLower = { (u: UInt16) in u >= 0x61 && u <= 0x7A }
        let isUpper = { (u: UInt16) in u >= 0x41 && u <= 0x5A }
        return isLower(previous) && isUpper(s[i])
    }
}
