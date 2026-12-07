import AppKit
import Highlighting
import Layouts
import SwiftUI

/// Colors for highlight role names (ADR 0111): the theme's `palette.syntax` in ink (ADR 0123), else system colors, so
/// they follow light/dark and the user's contrast settings (visual-design.md). The first matching prefix wins;
/// unknown captures stay plain. The colors are dynamic: they read the theme when drawn, so code highlighted before a
/// theme switch takes the new colors. Code in the Files panel and Find in Files uses the code theme's (ADR 0125).
enum SyntaxPalette {
    static let table = dynamic(.app)
    static let codeTable = dynamic(.code)

    private static func dynamic(_ scope: SyntaxScope) -> [(prefix: String, color: NSColor)] {
        system.map { entry in
            (entry.prefix, NSColor(name: nil) { _ in SyntaxColors.color(for: entry.prefix, scope: scope) ?? entry.color })
        }
    }

    /// The system colors, used where the theme names none.
    private static let system: [(prefix: String, color: NSColor)] = [
        ("comment", .secondaryLabelColor),
        ("string.special", .systemOrange),
        ("string", .systemRed),
        ("character", .systemRed),
        ("number", .systemOrange),
        ("boolean", .systemPink),
        ("constant.builtin", .systemPink),
        ("constant", .systemOrange),
        ("keyword", .systemPink),
        ("operator", .labelColor),
        ("type", .systemTeal),
        ("constructor", .systemTeal),
        ("function", .systemBlue),
        ("method", .systemBlue),
        ("attribute", .systemBrown),
        ("tag", .systemPink),
        ("property", .systemPurple),
        ("variable.builtin", .systemPink),
        ("label", .systemPurple),
        ("escape", .systemOrange),
        ("markup.heading", .systemBlue),
    ]

    static func color(for capture: String, scope: SyntaxScope = .app) -> Color? {
        nsColor(for: capture, scope: scope).map { Color(nsColor: $0) }
    }

    static func nsColor(for capture: String, scope: SyntaxScope = .app) -> NSColor? {
        (scope == .code ? codeTable : table).first { capture == $0.prefix || capture.hasPrefix($0.prefix + ".") }?.color
    }
}

enum SyntaxHighlighting {
    /// `text` with syntax colors applied; plain when the language is unknown.
    static func attributed(_ text: String, language: CodeLanguage?) -> AttributedString {
        var out = AttributedString(text)
        guard let language else { return out }
        let ns = text as NSString
        for span in Highlighter.shared.spans(for: text, language: language) {
            guard let color = SyntaxPalette.color(for: span.name),
                  NSMaxRange(span.range) <= ns.length,
                  let r = Range(span.range, in: text),
                  let lower = AttributedString.Index(r.lowerBound, within: out),
                  let upper = AttributedString.Index(r.upperBound, within: out) else { continue }
            out[lower..<upper].foregroundColor = color
        }
        return out
    }

    /// Highlights a whole snippet, then splits it into lines (multi-line strings and comments keep their
    /// color, which highlighting line by line would lose).
    static func lines(_ text: String, language: CodeLanguage?) -> [AttributedString] {
        let whole = attributed(text, language: language)
        var lines: [AttributedString] = []
        var start = whole.startIndex
        for i in whole.characters.indices where whole.characters[i] == "\n" {
            lines.append(AttributedString(whole[start..<i]))
            start = whole.characters.index(after: i)
        }
        if start < whole.endIndex { lines.append(AttributedString(whole[start...])) }
        return lines
    }

    /// The same, as AppKit strings for views that draw text themselves (the diff table, ADR 0071): one
    /// attributed string per line, colored from the whole snippet's spans.
    /// `spans` come from `Highlighter.shared.spans` (run off the main thread; they're Sendable, the strings aren't).
    static func nsLines(_ text: String, spans: [HighlightSpan], font: NSFont) -> [NSAttributedString] {
        let whole = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        do {
            let length = whole.length
            for span in spans where NSMaxRange(span.range) <= length {
                guard let color = SyntaxPalette.nsColor(for: span.name) else { continue }
                whole.addAttribute(.foregroundColor, value: color, range: span.range)
            }
        }
        var lines: [NSAttributedString] = []
        let ns = text as NSString
        var start = 0
        while start <= ns.length {
            let r = ns.range(of: "\n", range: NSRange(location: start, length: ns.length - start))
            let end = r.location == NSNotFound ? ns.length : r.location
            if r.location == NSNotFound, start == ns.length { break }
            lines.append(whole.attributedSubstring(from: NSRange(location: start, length: end - start)))
            if r.location == NSNotFound { break }
            start = end + 1
        }
        return lines
    }
}
