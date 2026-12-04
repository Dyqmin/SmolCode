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
