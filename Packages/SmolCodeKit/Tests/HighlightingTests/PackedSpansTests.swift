import Foundation
import Testing
@testable import Highlighting

struct PackedSpansTests {
    /// Packed spans read back as the spans giallo gave, in order.
    @Test func matchesUnpackedSpans() throws {
        let text = (0..<200).map { "let value\($0): String = \"item \($0)\" // note \($0)" }.joined(separator: "\n")
        let language = try #require(CodeLanguage("swift"))
        let spans = Highlighter.shared.spans(for: text, language: language)
        let packed = Highlighter.shared.packedSpans(for: text, language: language)
        #expect(!spans.isEmpty)
        #expect(packed.count == spans.count)
        #expect(Array(packed) == spans)
    }

    /// Spans whose gap or length doesn't fit 14 or 13 bits take the long form.
    @Test func longGapsAndLengthsRoundTrip() {
        var packed = PackedSpans()
        let raw: [(UInt32, UInt32, UInt8)] = [(0, 5, 1), (20_000, 3, 2), (20_003, 9_000, 3), (40_000, 1, 31), (40_001, 2, 4)]
        for (location, length, role) in raw { packed.append(location: location, length: length, role: role) }
        var iterator = packed.makeIterator()
        var read: [(UInt32, UInt32, UInt8)] = []
        while let span = iterator.nextRaw() { read.append((span.location, span.length, span.role)) }
        #expect(read.map(\.0) == raw.map(\.0) && read.map(\.1) == raw.map(\.1) && read.map(\.2) == raw.map(\.2))
    }
}
