import Foundation
import Markdown
import SwiftUI

/// Markdown as a flat list of blocks for transcript rows. Inline content becomes `AttributedString`
/// (bold, italic, code, links, strikethrough); blocks become separate views.
enum MarkdownBlock: Equatable, Sendable {
    case paragraph(AttributedString)
    case heading(level: Int, AttributedString)
    case code(language: String?, String)
    case listItem(depth: Int, marker: String, AttributedString)
    case quote(AttributedString)
    case rule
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
            case let c as CodeBlock: blocks.append(.code(language: c.language, c.code.hasSuffix("\n") ? String(c.code.dropLast()) : c.code))
            case let q as BlockQuote: blocks.append(.quote(q.children.compactMap { ($0 as? Paragraph).map(inline) }.reduce(AttributedString(), +)))
            case is ThematicBreak: blocks.append(.rule)
            case let list as UnorderedList: items(list.listItems, ordered: nil, depth: depth, into: &blocks)
            case let list as OrderedList: items(list.listItems, ordered: Int(list.startIndex), depth: depth, into: &blocks)
            case let html as HTMLBlock: blocks.append(.code(language: "html", html.rawHTML))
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
            s.font = .system(.body, design: .monospaced)
            s.backgroundColor = Color.secondary.opacity(0.12)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.indices, id: \.self) { i in
                block(blocks[i])
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func block(_ b: MarkdownBlock) -> some View {
        switch b {
        case .paragraph(let s):
            Text(s).fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let s):
            Text(s).font(level <= 1 ? .title2 : level == 2 ? .title3 : .headline).fixedSize(horizontal: false, vertical: true)
        case .code(_, let code):
            Text(code)
                .font(.system(.callout, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        case .listItem(let depth, let marker, let s):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).foregroundStyle(.secondary)
                Text(s).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(depth) * 16)
        case .quote(let s):
            Text(s).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 3) }
        case .rule:
            Divider()
        }
    }
}
