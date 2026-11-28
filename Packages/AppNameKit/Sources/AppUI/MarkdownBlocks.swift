import Layouts
import Foundation
import Highlighting
import Markdown
import SwiftUI

/// Markdown as a flat list of blocks for transcript rows. Inline content becomes `AttributedString`
/// (bold, italic, code, links, strikethrough); blocks become separate views.
enum MarkdownBlock: Equatable, Sendable {
    case paragraph(AttributedString)
    case heading(level: Int, AttributedString)
    case code(language: String?, String, highlighted: AttributedString? = nil)
    case listItem(depth: Int, marker: String, AttributedString)
    case quote(AttributedString)
    case rule
    case table(header: [AttributedString], rows: [[AttributedString]])
}

enum MarkdownBlocks {
    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        collect(Document(parsing: text), depth: 0, into: &blocks)
        return blocks
    }

    private static func collect(_ markup: any Markup, depth: Int, into blocks: inout [MarkdownBlock]) {
        for child in markup.children { block(child, depth: depth, into: &blocks) }
    }

    private static func block(_ child: any Markup, depth: Int, into blocks: inout [MarkdownBlock]) {
        do {
            switch child {
            case let p as Paragraph: blocks.append(.paragraph(inline(p)))
            case let h as Heading: blocks.append(.heading(level: h.level, inline(h)))
            case let c as CodeBlock:
                let code = c.code.hasSuffix("\n") ? String(c.code.dropLast()) : c.code
                let language = CodeLanguage(fenceTag: c.language)
                blocks.append(.code(language: c.language, code,
                                    highlighted: language.map { SyntaxHighlighting.attributed(code, language: $0) }))
            case let q as BlockQuote: blocks.append(.quote(q.children.compactMap { ($0 as? Paragraph).map(inline) }.reduce(AttributedString(), +)))
            case is ThematicBreak: blocks.append(.rule)
            case let list as UnorderedList: items(list.listItems, ordered: nil, depth: depth, into: &blocks)
            case let list as OrderedList: items(list.listItems, ordered: Int(list.startIndex), depth: depth, into: &blocks)
            case let html as HTMLBlock: blocks.append(.code(language: "html", html.rawHTML, highlighted: nil))
            case let t as Markdown.Table:
                blocks.append(.table(header: t.head.cells.map(inline), rows: t.body.rows.map { $0.cells.map(inline) }))
            default: collect(child, depth: depth, into: &blocks)
            }
        }
    }

    private static func items(_ items: some Sequence<ListItem>, ordered start: Int?, depth: Int, into blocks: inout [MarkdownBlock]) {
        for (i, item) in items.enumerated() {
            let marker = start.map { "\($0 + i)." } ?? (item.checkbox == .checked ? "☑" : item.checkbox == .unchecked ? "☐" : "•")
            var first = true
            for child in item.children {
                if let p = child as? Paragraph, first {
                    blocks.append(.listItem(depth: depth, marker: marker, inline(p)))
                    first = false
                } else {
                    block(child, depth: depth + 1, into: &blocks)
                }
            }
        }
    }

    /// One paragraph of a message as inline text, for previews like the Catch-up card: the first
    /// paragraph (where a reply states its conclusion), or the last one when the message ends with a
    /// question (that's what the user has to answer).
    static func plainSummary(_ text: String, preferLast: Bool = false) -> AttributedString {
        let paragraphs = parse(text).compactMap { block -> AttributedString? in
            if case .paragraph(let s) = block { s } else { nil }
        }
        return (preferLast ? paragraphs.last : paragraphs.first) ?? AttributedString(text)
    }

    /// A file path rather than an identifier: has a slash, or ends in a short file extension (`App.swift`),
    /// and has no spaces or call parentheses.
    static func looksLikePath(_ code: String) -> Bool {
        guard !code.isEmpty, !code.contains(" "), !code.contains("("), !code.hasPrefix("-") else { return false }
        if code.contains("/") { return code.count > 1 }
        guard let dot = code.lastIndex(of: "."), dot != code.startIndex else { return false }
        let ext = code[code.index(after: dot)...]
        return (1...5).contains(ext.count) && ext.allSatisfy { $0.isLetter || $0.isNumber } && ext.contains { $0.isLetter }
            && ext.lowercased() == ext && !code[..<dot].contains(".")
    }

    /// Walks inline children into one AttributedString.
    static func inline(_ markup: any Markup) -> AttributedString {
        var out = AttributedString()
        for child in markup.children { out += inlineNode(child) }
        return out
    }

    private static func inlineNode(_ node: any Markup) -> AttributedString {
        switch node {
        case let t as Markdown.Text: return AttributedString(t.string)
        case is SoftBreak: return AttributedString(" ")
        case is LineBreak: return AttributedString("\n")
        case let c as InlineCode:
            var s = AttributedString(c.code)
            s.inlinePresentationIntent = .code  // monospaced at the surrounding size
            // Faintly accent-tinted chips (ADR 0065); file paths read apart from identifiers.
            let palette = Palette()
            s.backgroundColor = palette.accentColor.opacity(0.13)
            if looksLikePath(c.code) { s.foregroundColor = palette.color(\.path) }
            return s
        case let e as Emphasis:
            var s = inline(e)
            s.inlinePresentationIntent = (s.inlinePresentationIntent ?? []).union(.emphasized)
            return s
        case let st as Strong:
            var s = inline(st)
            s.inlinePresentationIntent = (s.inlinePresentationIntent ?? []).union(.stronglyEmphasized)
            return s
        case let st as Strikethrough:
            var s = inline(st)
            s.strikethroughStyle = .single
            return s
        case let l as Markdown.Link:
            var s = inline(l)
            if let dest = l.destination, let url = URL(string: dest) { s.link = url }
            return s
        case let i as Markdown.Image:
            return AttributedString("[image: \(i.plainText)]")
        case let h as InlineHTML:
            return AttributedString(h.rawHTML)
        default:
            return inline(node)
        }
    }
}

/// Renders parsed blocks.
struct MarkdownView: View {
    var blocks: [MarkdownBlock]
    @Environment(\.theme) private var theme
    private var type: Typography { theme.type }

    var body: some View {
        VStack(alignment: .leading, spacing: type.blockSpacing) {
            ForEach(blocks.indices, id: \.self) { i in
                block(blocks[i])
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func block(_ b: MarkdownBlock) -> some View {
        switch b {
        case .paragraph(let s):
            Text(s).font(.system(size: type.prose)).lineSpacing(type.proseLineSpacing).fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let s):
            Text(s).font(.system(size: type.prose + (level == 1 ? 5 : level == 2 ? 3 : 1), weight: .semibold))
                .foregroundStyle(theme.surface == .ink ? AnyShapeStyle(theme.palette.color(\.heading)) : AnyShapeStyle(.primary))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
        case .code(let language, let code, let highlighted):
            VStack(alignment: .leading, spacing: 6) {
                if let language, !language.isEmpty {
                    Text(language).font(.caption2.weight(.medium)).foregroundStyle(.tertiary)
                }
                Text(highlighted ?? AttributedString(code))
                    .font(.system(size: type.code, design: .monospaced))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .wash(radius: 10, opacity: 0.05)
        case .listItem(let depth, let marker, let s):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).foregroundStyle(.secondary).monospacedDigit()
                Text(s).lineSpacing(type.proseLineSpacing).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: type.prose))
            .padding(.leading, CGFloat(depth) * 16)
        case .table(let header, let rows):
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow { ForEach(header.indices, id: \.self) { Text(header[$0]).font(.system(size: type.secondary, weight: .semibold)) } }
                Divider()
                ForEach(rows.indices, id: \.self) { r in
                    GridRow {
                        ForEach(rows[r].indices, id: \.self) { Text(rows[r][$0]).font(.system(size: type.secondary)).fixedSize(horizontal: false, vertical: true) }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .wash(radius: 10, opacity: 0.04)
        case .quote(let s):
            Text(s).font(.system(size: type.prose)).lineSpacing(type.proseLineSpacing).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 3) }
        case .rule:
            Divider()
        }
    }
}
