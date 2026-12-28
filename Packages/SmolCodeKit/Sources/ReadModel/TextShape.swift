/// How many lines a text takes at any width, counted once and without laying it out: a row's height is estimated from it until
/// it's decoded (ADR 0189).
public struct TextShape: Sendable, Equatable {
    /// The lengths of line the wraps are counted at, in characters. A column between two of them takes a number between theirs.
    static let columns: [Int32] = [25, 40, 60, 80, 105]

    /// Lines with nothing in them.
    public private(set) var empty: Int32 = 0
    /// The other lines, wrapped at each of `columns`.
    private var wrapped = (Int32(0), Int32(0), Int32(0), Int32(0), Int32(0))

    public init() {}

    public init(_ text: String) { self.init(utf8: text.utf8) }
    public init(_ text: Substring) { self.init(utf8: text.utf8) }

    private init(utf8: some Collection<UInt8>) {
        // The bytes themselves: through the string's own iterator this took twenty times as long.
        if utf8.withContiguousStorageIfAvailable({ count($0) }) == nil { Array(utf8).withUnsafeBufferPointer { count($0) } }
    }

    private mutating func count(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard !bytes.isEmpty else { return }
        var length: Int32 = 0
        for byte in bytes {
            if byte < 0x80 {
                if byte == UInt8(ascii: "\n") { end(&length) } else { length &+= 1 }
            } else if byte >= 0xC0 {  // a character's first byte; the others count for nothing
                // Chinese, Japanese, Korean and emoji are about twice as wide as a letter.
                length &+= (0xE3...0xED).contains(byte) || byte >= 0xF0 ? 2 : 1
            }
        }
        end(&length)
    }

    private mutating func end(_ length: inout Int32) {
        guard length > 0 else { empty += 1; return }
        // `columns`, written out: this runs for every line of every reply.
        wrapped.0 += (length + 24) / 25
        wrapped.1 += (length + 39) / 40
        wrapped.2 += (length + 59) / 60
        wrapped.3 += (length + 79) / 80
        wrapped.4 += (length + 104) / 105
        length = 0
    }

    /// The lines that hold something in a column `characters` wide.
    public func lines(at characters: Double) -> Double {
        let counts = [wrapped.0, wrapped.1, wrapped.2, wrapped.3, wrapped.4]
        let narrow = Double(Self.columns[0])
        guard characters > narrow else { return Double(counts[0]) * narrow / max(characters, 1) }
        guard let i = Self.columns.firstIndex(where: { Double($0) >= characters }) else { return Double(counts[counts.count - 1]) }
        // Wrapped lines go with one over the width.
        let a = 1 / Double(Self.columns[i - 1]), b = 1 / Double(Self.columns[i])
        return Double(counts[i]) + Double(counts[i - 1] - counts[i]) * (1 / characters - b) / (a - b)
    }

    public static func += (a: inout TextShape, b: TextShape) {
        a.empty += b.empty
        a.wrapped.0 += b.wrapped.0; a.wrapped.1 += b.wrapped.1; a.wrapped.2 += b.wrapped.2; a.wrapped.3 += b.wrapped.3; a.wrapped.4 += b.wrapped.4
    }

    public static func == (a: TextShape, b: TextShape) -> Bool { a.empty == b.empty && a.wrapped == b.wrapped }
}

/// What a prompt's or reply's row shows, as far as its height goes.
public struct RowShape: Sendable, Equatable {
    public var text = TextShape()
    /// The code between a prompt's fences, which has cards of its own in the bubble, and how many of them.
    public var code = TextShape()
    public var codeCards: Int32 = 0
    /// The breaks between a prompt's texts and code.
    public var breaks: Int32 = 0
    /// Cards in or above a prompt's bubble (excerpts, code comments, shell runs), and the lines they show. They're cut to a few,
    /// however long what they hold is.
    public var cards: Int32 = 0
    public var cardLines: Int32 = 0
    public var hasImages = false

    public init() {}

    /// Lines a card shows at most, as the views cut them.
    static let excerptLines = 6, commentLines = 3, shellLines = 15

    /// A prompt's: `text` is all of it, as sent.
    public init(prompt text: String) {
        // Most prompts have nothing in front of their text.
        guard let first = text.utf8.first(where: { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\n") }) else { return }
        guard first == UInt8(ascii: "<") || text.hasPrefix("In `") || text.hasPrefix("Background (") || text.hasPrefix("Task (") else {
            addMessage(text)
            return
        }
        let (runs, message) = ShellBlocks.split(text)
        for run in runs {
            cards += 1
            // Cut before it's wrapped, unlike the others.
            var left = Self.shellLines
            for output in [run.stdout, run.stderr] where !output.isEmpty && left > 0 {
                for line in output.split(separator: "\n", maxSplits: left, omittingEmptySubsequences: false).prefix(left) {
                    // In smaller type and the whole column, where the bubble's text has less: a third more fits.
                    self.text += TextShape(line.prefix(line.count * 3 / 4))
                    left -= 1
                }
            }
        }
        if let brief = NestedBrief(message) {
            cards += 1
            self.text += TextShape(brief.task)
            return
        }
        let quoted = PromptQuotes.parse(message)
        for quote in quoted.quotes {
            if quote.kind == .attach { addCard(quote.text, most: Self.excerptLines, columns: 32) } else { self.text += TextShape(quote.text) }
        }
        let commented = PromptComments.parse(quoted.body)
        for comment in commented.comments {
            addCard(comment.code, most: Self.commentLines)
            self.text += TextShape(comment.text)
        }
        addMessage(commented.body)
    }

    /// The text, cut at its fences as the bubble does: the fences and the empty lines around them don't show.
    private mutating func addMessage(_ message: String) {
        let parts = PromptFences.split(message)
        for part in parts {
            switch part {
            case .text(let text): self.text += TextShape(text)
            case .code(let code):
                self.code += TextShape(code)
                codeCards += 1
            }
        }
        breaks += Int32(max(parts.count - 1, 0))
    }

    /// A card of `text`, cut to `most` lines after wrapping. `columns`: about what fits in one.
    private mutating func addCard(_ text: String, most: Int, columns: Int = 80) {
        cards += 1
        // Only what can show: an attached file may have thousands of lines.
        let lines = text.split(separator: "\n", maxSplits: most, omittingEmptySubsequences: false).prefix(most)
        cardLines += Int32(min(most, lines.reduce(0) { $0 + max(1, ($1.utf8.count + columns - 1) / columns) }))
    }
}
