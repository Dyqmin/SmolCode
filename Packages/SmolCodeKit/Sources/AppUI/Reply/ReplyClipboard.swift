import AppKit

/// What Copy writes for a selection in a reply (ADR 0083): semantic HTML with no colors or fonts, so the app
/// it's pasted into styles it (lists, bold, code, links, tables survive), and Markdown as the plain text.
/// Built from the reply's blocks (`.replyBlock` on every character), so drawn things like list markers and
/// code labels come back as structure, not as characters.
enum ReplyClipboard {
    struct Copy: Equatable {
        var html: String
        var markdown: String
    }

    static func render(_ text: NSAttributedString, blocks: [MarkdownBlock], range: NSRange) -> Copy {
        var parts: [(block: Int, range: NSRange)] = []
        text.enumerateAttribute(.replyBlock, in: range) { value, sub, _ in
            guard let index = value as? Int, blocks.indices.contains(index) else { return }
            if let last = parts.last, last.block == index {
                parts[parts.count - 1].range = NSUnionRange(last.range, sub)
            } else {
                parts.append((index, sub))
            }
        }
        var html = "", markdown: [String] = []
        var list = ListWriter()
        for (i, part) in parts.enumerated() {
            let sub = trimmed(part.range, in: text)
            guard sub.length > 0 || isEmptyBlock(blocks[part.block]) else { continue }
            let block = blocks[part.block]
            if case .listItem = block {} else { html += list.close() }
            switch block {
            case .paragraph:
                html += "<p>\(inlineHTML(text, sub))</p>"
                markdown.append(inlineMarkdown(text, sub))
            case .heading(let level, _):
                let n = min(max(level, 1), 6)
                html += "<h\(n)>\(inlineHTML(text, sub, plain: true))</h\(n)>"
                markdown.append(String(repeating: "#", count: n) + " " + inlineMarkdown(text, sub, plain: true))
            case .listItem(let depth, let marker, _):
                let ordered = marker.hasSuffix(".")
                html += list.item(depth: depth, ordered: ordered, start: Int(marker.dropLast()) ?? 1, html: inlineHTML(text, sub))
                let bullet = ordered ? marker : marker == "☑" ? "- [x]" : marker == "☐" ? "- [ ]" : "-"
                let line = String(repeating: "  ", count: depth) + bullet + " " + inlineMarkdown(text, sub)
                // Items of one list are one Markdown block: no blank line between them.
                if i > 0, case .listItem = blocks[parts[i - 1].block], !markdown.isEmpty {
                    markdown[markdown.count - 1] += "\n" + line
                } else {
                    markdown.append(line)
                }
            case .quote:
                html += "<blockquote><p>\(inlineHTML(text, sub))</p></blockquote>"
                markdown.append("> " + inlineMarkdown(text, sub))
            case .rule:
                html += "<hr>"
                markdown.append("---")
            case .code(let language, _, _):
                let code = (text.string as NSString).substring(with: sub)
                html += "<pre><code>\(escape(code))</code></pre>"
                markdown.append("```\(language ?? "")\n\(code)\n```")
            case .table(let header, _):
                let rows = tableRows(text, sub)
                let head = header.map { String($0.characters) }
                html += "<table><thead><tr>" + head.map { "<th>\(escape($0))</th>" }.joined() + "</tr></thead><tbody>"
                    + rows.map { "<tr>" + $0.map { "<td>\($0.html)</td>" }.joined() + "</tr>" }.joined() + "</tbody></table>"
                markdown.append((["| " + head.joined(separator: " | ") + " |", "|" + head.map { _ in "---|" }.joined()]
                    + rows.map { "| " + $0.map(\.markdown).joined(separator: " | ") + " |" }).joined(separator: "\n"))
            }
        }
        html += list.close()
        return Copy(html: "<meta charset=\"utf-8\">" + html, markdown: markdown.joined(separator: "\n\n"))
    }

    private static func isEmptyBlock(_ b: MarkdownBlock) -> Bool { if case .rule = b { true } else { false } }

    /// The range without line breaks, zero-width spaces and the thin spaces around code at its ends.
    private static func trimmed(_ r: NSRange, in text: NSAttributedString) -> NSRange {
        let ns = text.string as NSString
        let drop: Set<unichar> = [0x0A, 0x2028, 0x200B, 0x2009]
        var r = r
        while r.length > 0, drop.contains(ns.character(at: r.location)) { r.location += 1; r.length -= 1 }
        while r.length > 0, drop.contains(ns.character(at: NSMaxRange(r) - 1)) { r.length -= 1 }
        return r
    }

    /// The selected cells of a table, row by row (each cell is a paragraph in an `NSTextTableBlock`).
    private static func tableRows(_ text: NSAttributedString, _ range: NSRange) -> [[(html: String, markdown: String)]] {
        var rows: [Int: [Int: (html: String, markdown: String)]] = [:]
        var columns = 0
        let ns = text.string as NSString
        ns.enumerateSubstrings(in: range, options: [.byParagraphs, .substringNotRequired]) { _, cell, _, _ in
            guard cell.location < text.length,
                  let p = text.attribute(.paragraphStyle, at: cell.location, effectiveRange: nil) as? NSParagraphStyle,
                  let block = p.textBlocks.first as? NSTextTableBlock, block.startingRow > 0 else { return }
            columns = max(columns, block.table.numberOfColumns)
            rows[block.startingRow, default: [:]][block.startingColumn] = (inlineHTML(text, cell), inlineMarkdown(text, cell))
        }
        return rows.keys.sorted().map { r in (0..<columns).map { rows[r]?[$0] ?? ("", "") } }
    }

    // MARK: Inline

    private struct Run {
        var text: String
        var bold = false, italic = false, code = false, strike = false
        var link: URL?
    }

    /// The runs of `range`, styles read back from the attributes; the thin spaces around code are dropped.
    private static func runs(_ text: NSAttributedString, _ range: NSRange, plain: Bool) -> [Run] {
        var out: [Run] = []
        text.enumerateAttributes(in: range) { attrs, sub, _ in
            var s = (text.string as NSString).substring(with: sub)
            let code = attrs[.replyInlineCode] != nil
            if !code { s = s.replacingOccurrences(of: "\u{2009}", with: "") }
            s = s.replacingOccurrences(of: "\u{200B}", with: "")
            guard !s.isEmpty else { return }
            var run = Run(text: s, code: code)
            if !plain, let font = attrs[.font] as? NSFont {
                let traits = font.fontDescriptor.symbolicTraits
                run.bold = traits.contains(.bold)
                run.italic = traits.contains(.italic)
            }
            run.strike = attrs[.strikethroughStyle] != nil
            run.link = attrs[.link] as? URL
            // Attributes that don't style (the list marker, the block index) split runs: join them back.
            if let last = out.last, last.bold == run.bold, last.italic == run.italic, last.code == run.code,
               last.strike == run.strike, last.link == run.link {
                out[out.count - 1].text += run.text
            } else {
                out.append(run)
            }
        }
        return out
    }

    static func inlineHTML(_ text: NSAttributedString, _ range: NSRange, plain: Bool = false) -> String {
        runs(text, range, plain: plain).map { r in
            var s = escape(r.text)
            if r.code { s = "<code>\(s)</code>" }
            if r.italic { s = "<em>\(s)</em>" }
            if r.bold { s = "<strong>\(s)</strong>" }
            if r.strike { s = "<s>\(s)</s>" }
            if let link = r.link { s = "<a href=\"\(escape(link.absoluteString))\">\(s)</a>" }
            return s
        }.joined()
    }

    static func inlineMarkdown(_ text: NSAttributedString, _ range: NSRange, plain: Bool = false) -> String {
        runs(text, range, plain: plain).map { r in
            var s = r.text
            if r.code { s = "`\(s)`" }
            if r.italic { s = "*\(s)*" }
            if r.bold { s = "**\(s)**" }
            if r.strike { s = "~~\(s)~~" }
            if let link = r.link { s = "[\(s)](\(link.absoluteString))" }
            return s
        }.joined()
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Nested `<ul>`/`<ol>`: an item's `<li>` stays open while deeper items follow, so they nest inside it.
    private struct ListWriter {
        var open: [Bool] = []  // ordered, per level

        mutating func item(depth: Int, ordered: Bool, start: Int, html: String) -> String {
            var out = ""
            if open.count > depth + 1 { out += close(to: depth + 1) }
            if open.count == depth + 1 {
                if open.last != ordered { out += close(to: depth) } else { out += "</li>" }
            }
            while open.count < depth + 1 {
                out += ordered && open.count == depth ? (start == 1 ? "<ol>" : "<ol start=\"\(start)\">") : (ordered ? "<ol>" : "<ul>")
                open.append(ordered)
            }
            return out + "<li>" + html
        }

        mutating func close(to level: Int = 0) -> String {
            var out = ""
            while open.count > level { out += "</li>" + (open.removeLast() ? "</ol>" : "</ul>") }
            return out
        }
    }
}
