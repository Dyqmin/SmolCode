import Layouts
import Foundation
import Highlighting
import Markdown
import ReadModel
import SwiftUI

/// Markdown as a flat list of blocks for transcript rows. Inline content becomes `AttributedString`
/// (bold, italic, code, links, strikethrough); blocks become separate views.
enum MarkdownBlock: Hashable, Sendable {
    case paragraph(AttributedString)
    case heading(level: Int, AttributedString)
    case code(language: String?, String, highlighted: AttributedString? = nil)
    case listItem(depth: Int, marker: String, AttributedString)
    case quote(AttributedString)
    case rule
    case table(header: [AttributedString], rows: [[AttributedString]])
}

extension MarkdownBlock {
    /// Whether a link in the block goes to a pull request: its text shows the PR's title (ADR 0153).
    var linksPullRequest: Bool {
        let texts: [AttributedString] = switch self {
        case .paragraph(let a), .heading(_, let a), .listItem(_, _, let a), .quote(let a): [a]
        case .table(let header, let rows): header + rows.flatMap { $0 }
        case .code, .rule: []
        }
        return texts.contains { $0.runs.contains { run in run.link.map { PullRequests.ref($0) != nil } ?? false } }
    }
}

enum MarkdownBlocks {
    static func parse(_ text: String) -> [MarkdownBlock] { parseTracked(text).blocks }

    /// The blocks, and where each top-level block starts: its first line (from 1) and the index of its first block (nil
    /// when the parser didn't say where one starts). A growing reply is parsed again only from where text added later
    /// can change it (`StreamingMarkdown`).
    static func parseTracked(_ text: String) -> (blocks: [MarkdownBlock], starts: [(line: Int, block: Int)]?) {
        var blocks: [MarkdownBlock] = []
        var starts: [(line: Int, block: Int)]? = []
        for child in Document(parsing: text).children {
            if let line = child.range?.lowerBound.line { starts?.append((line, blocks.count)) } else { starts = nil }
            block(child, depth: 0, into: &blocks)
        }
        return (blocks, starts)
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
            // "2. 144." is a list inside an item, with nothing in it: the number is what was written, so it's the text.
            if item.childCount == 0 || bareNumber(in: item) != nil {
                blocks.append(.listItem(depth: depth, marker: marker, AttributedString(bareNumber(in: item) ?? "")))
                continue
            }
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

    /// The number of an item holding only an empty numbered item ("144.").
    private static func bareNumber(in item: ListItem) -> String? {
        guard item.childCount == 1, let list = item.child(at: 0) as? OrderedList, list.childCount == 1,
              let inner = list.child(at: 0) as? ListItem else { return nil }
        if inner.childCount == 0 { return "\(list.startIndex)." }
        return bareNumber(in: inner).map { "\(list.startIndex). \($0)" }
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
            s.inlinePresentationIntent = .code  // monospaced at the surrounding size; the chip is drawn by `InlineText`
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
            if let dest = l.destination, let url = URL(string: dest) { s.link = url; s.underlineStyle = .single }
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
        // Links are a calm blue, not the accent (ADR 0066).
        .tint(theme.surface == .ink ? theme.palette.color(\.link) : Color(nsColor: .linkColor))
    }

    @ViewBuilder private func block(_ b: MarkdownBlock) -> some View {
        switch b {
        case .paragraph(let s):
            InlineText(s).font(.reply(size: type.prose)).lineSpacing(type.proseLineSpacing).fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let s):
            InlineText(s).font(.reply(size: type.prose + (level == 1 ? 5 : level == 2 ? 3 : 1), weight: .semibold))  // raw: headings step up from prose
                .foregroundStyle(theme.surface == .ink ? AnyShapeStyle(theme.palette.color(\.heading)) : AnyShapeStyle(.primary))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, theme.spacing.s)
        case .code(let language, let code, let highlighted):
            VStack(alignment: .leading, spacing: theme.spacing.s) {
                if let language, !language.isEmpty {
                    Text(language).font(.ui(.caption2).weight(.medium)).foregroundStyle(.textTertiary)
                }
                Text(highlighted ?? AttributedString(code))
                    .font(.replyMono(size: type.code))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(theme.spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .wash(radius: theme.radius.medium, opacity: 0.05)
        case .listItem(let depth, let marker, let s):
            HStack(alignment: .firstTextBaseline, spacing: theme.spacing.s) {
                Text(marker).foregroundStyle(.textSecondary).monospacedDigit()
                InlineText(s).lineSpacing(type.proseLineSpacing).fixedSize(horizontal: false, vertical: true)
            }
            .font(.reply(size: type.prose))
            .padding(.leading, CGFloat(depth) * 16)
        case .table(let header, let rows):
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow { ForEach(header.indices, id: \.self) { Text(header[$0]).font(.reply(size: type.secondary, weight: .semibold)) } }
                Divider()
                ForEach(rows.indices, id: \.self) { r in
                    GridRow {
                        ForEach(rows[r].indices, id: \.self) { Text(rows[r][$0]).font(.reply(size: type.secondary)).fixedSize(horizontal: false, vertical: true) }
                    }
                }
            }
            .padding(theme.spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .wash(radius: theme.radius.medium, opacity: 0.04)
        case .quote(let s):
            InlineText(s).font(.reply(size: type.prose)).lineSpacing(type.proseLineSpacing).foregroundStyle(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, theme.spacing.m)
                .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 3) }
        case .rule:
            Divider()
        }
    }
}

/// Inline text of a reply, with `code` spans drawn as chips: a neutral shade between text and background
/// with small rounded corners, like the desktop app (ADR 0066). An AttributedString background can't be
/// rounded, so the spans are marked and a `TextRenderer` draws the chips under the glyphs.
struct InlineText: View {
    let text: AttributedString
    init(_ text: AttributedString) { self.text = text }

    var body: some View {
        Self.text(text).textRenderer(InlineCodeRenderer())
    }

    /// The runs as one Text; code runs carry `InlineCodeChip` and get a thin space on each side, so the chip's
    /// padding doesn't touch the neighboring letters.
    static func text(_ s: AttributedString) -> SwiftUI.Text {
        var out = SwiftUI.Text("")
        for (intent, range) in s.runs[\.inlinePresentationIntent] {
            let piece = SwiftUI.Text(AttributedString(s[range]))
            if intent?.contains(.code) == true {
                out = out + SwiftUI.Text("\u{2009}") + piece.customAttribute(InlineCodeChip()) + SwiftUI.Text("\u{2009}")
            } else {
                out = out + piece
            }
        }
        return out
    }
}

/// Marks a code span for `InlineCodeRenderer`.
struct InlineCodeChip: TextAttribute {}

/// Draws a rounded chip behind each code span (merging runs of one span on a line), then the text.
struct InlineCodeRenderer: TextRenderer {
    static let radius: CGFloat = 3.5
    static let padding = CGSize(width: 3, height: 1)

    func draw(layout: SwiftUI.Text.Layout, in ctx: inout GraphicsContext) {
        let fill = GraphicsContext.Shading.color(.primary.opacity(0.1))
        for line in layout {
            var span: CGRect?
            for run in line {
                if run[InlineCodeChip.self] != nil {
                    let r = run.typographicBounds.rect
                    span = span.map { $0.union(r) } ?? r
                } else if let s = span {
                    chip(s, fill, &ctx); span = nil
                }
            }
            if let s = span { chip(s, fill, &ctx) }
        }
        for line in layout { ctx.draw(line) }
    }

    private func chip(_ r: CGRect, _ fill: GraphicsContext.Shading, _ ctx: inout GraphicsContext) {
        let rect = r.insetBy(dx: -Self.padding.width, dy: -Self.padding.height)
        ctx.fill(Path(roundedRect: rect, cornerRadius: Self.radius, style: .continuous), with: fill)
    }
}
