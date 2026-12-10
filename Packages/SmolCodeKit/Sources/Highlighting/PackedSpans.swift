import Foundation

/// Highlight spans packed 4 bytes each, in order: the gap since the previous span's end (14 bits), the length
/// (13 bits) and the role index (5 bits). A span that doesn't fit takes 4 words: a word with role 0, then the
/// gap, the length and the role in full. Read in order (`Sequence`); `HighlightSpan` is 32 bytes.
public struct PackedSpans: Sendable, Equatable, Sequence {
    private var words: [UInt32] = []
    public private(set) var count = 0
    private var end: UInt32 = 0

    public init() {}

    mutating func reserve(_ n: Int) { words.reserveCapacity(n) }

    mutating func append(location: UInt32, length: UInt32, role: UInt8) {
        let gap = location &- end
        if location >= end, gap < 1 << 14, length < 1 << 13, role != 0, role < 32 {
            words.append(gap | length << 14 | UInt32(role) << 27)
        } else {
            words.append(0)
            words.append(location)  // overflow entries store the location itself
            words.append(length)
            words.append(UInt32(role))
        }
        end = location + length
        count += 1
    }

    public var isEmpty: Bool { count == 0 }

    public func makeIterator() -> Iterator { Iterator(words: words) }

    /// A place to start reading other than the first span: the span at `location` and what came before it.
    public struct Checkpoint: Sendable {
        let index: Int
        /// Where the span before it ends (0 for the first).
        public let end: UInt32
        /// Where the checkpoint's span starts.
        public let location: UInt32
    }

    /// Every `stride`-th span's checkpoint, in order: with them the span at an offset is found without reading
    /// every span before it.
    public func checkpoints(every stride: Int) -> [Checkpoint] {
        var checkpoints: [Checkpoint] = []
        checkpoints.reserveCapacity(count / stride + 1)
        var iterator = makeIterator()
        var n = 0
        while true {
            let (index, end) = (iterator.index, iterator.end)
            guard let span = iterator.nextRaw() else { break }
            if n % stride == 0 { checkpoints.append(Checkpoint(index: index, end: end, location: span.location)) }
            n += 1
        }
        return checkpoints
    }

    /// Reads from `checkpoint`'s span on.
    public func makeIterator(from checkpoint: Checkpoint) -> Iterator {
        Iterator(words: words, index: checkpoint.index, end: checkpoint.end)
    }

    public struct Iterator: IteratorProtocol {
        let words: [UInt32]
        var index = 0
        var end: UInt32 = 0

        public mutating func next() -> HighlightSpan? {
            guard let (location, length, role) = nextRaw() else { return nil }
            return HighlightSpan(range: NSRange(location: Int(location), length: Int(length)),
                                 name: Highlighter.roleNames[Int(role)])
        }

        /// The next span as numbers: no String, for hot loops.
        public mutating func nextRaw() -> (location: UInt32, length: UInt32, role: UInt8)? {
            guard index < words.count else { return nil }
            let word = words[index]
            let location: UInt32, length: UInt32, role: UInt8
            if word >> 27 == 0 {
                (location, length, role) = (words[index + 1], words[index + 2], UInt8(words[index + 3]))
                index += 4
            } else {
                (location, length, role) = (end + word & 0x3FFF, word >> 14 & 0x1FFF, UInt8(word >> 27))
                index += 1
            }
            end = location + length
            return (location, length, role)
        }
    }

    /// The role's name (`keyword`, `string`, …).
    public static func roleName(_ role: UInt8) -> String { Highlighter.roleNames[Int(role)] }
}
