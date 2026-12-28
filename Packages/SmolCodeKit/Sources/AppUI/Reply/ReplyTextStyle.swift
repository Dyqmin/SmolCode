import AppKit
import Layouts

/// Which view draws a reply's Markdown. AppKit text (the default) is one selectable text per reply, so a
/// selection runs across paragraphs, lists, code and tables (ADR 0082). SwiftUI is the earlier renderer, kept
/// for comparison: `-replyRenderer swiftUI` at launch.
enum ReplyRenderer: String, Sendable {
    case appKit, swiftUI

    static let current: ReplyRenderer = UserDefaults.standard.string(forKey: "replyRenderer").flatMap(Self.init) ?? .appKit
}

/// The values a reply's look depends on, all from the `Theme` (and the cache key for the built text).
struct ReplyTextStyle: Hashable, Sendable {
    var prose: CGFloat
    var lineSpacing: CGFloat
    var blockSpacing: CGFloat
    var code: CGFloat
    /// Inside padding of code cards and tables (`spacing.m`).
    var cardPadding: CGFloat
    /// Gap between a list marker and its text, above a heading, under a code label (`spacing.s`).
    var gap: CGFloat
    /// `PullRequestDirectory.version`: a PR title arriving builds the replies' text again (ADR 0153).
    var pullRequests = PullRequestDirectory.shared.version
    /// Cell padding and inline chip padding (`spacing.xs`).
    var tight: CGFloat
    /// One nesting step of a list, and a quote's indent (`spacing.ml`).
    var indentStep: CGFloat
    /// How far a list's text sits in from the paragraph edge, per level: the marker's gutter (2 × `spacing.ml`).
    var listIndent: CGFloat { indentStep * 2 }
    /// A table row's padding above and below its text (`spacing.s`, ADR 0087).
    var tableCellPadding: CGFloat { gap }
    /// Between wrapped lines in a table cell: half the prose's, so a row reads as one item (ADR 0087).
    var tableLineSpacing: CGFloat { lineSpacing / 2 }
    /// Card corners (`radius.medium`) and inline chip corners (3.5, `InlineCodeRenderer`).
    var cardRadius: CGFloat
    var chipRadius: CGFloat
    /// The readable column's width: tables split it between columns by their content.
    var columnWidth: CGFloat
    var ink: Bool
    /// Dark ink: washes are white over the dark shades (light ink and system use black).
    var darkInk: Bool
    var body: String
    var heading: String
    var link: String
    /// The theme's third text level, for labels in replies (a code block's language; ADR 0168).
    var textTertiary: String
    /// Font families from the theme (ADR 0089): the system font unless a preset says otherwise.
    var family: String
    var monoFamily: String

    init(_ theme: Theme) {
        prose = theme.type.prose
        lineSpacing = theme.type.proseLineSpacing
        blockSpacing = theme.type.blockSpacing
        code = theme.type.code
        cardPadding = theme.spacing.m
        gap = theme.spacing.s
        tight = theme.spacing.xs
        indentStep = theme.spacing.ml
        cardRadius = theme.radius.medium
        chipRadius = InlineCodeRenderer.radius
        columnWidth = theme.readableWidth
        ink = theme.surface == .ink
        darkInk = theme.isDarkInk
        body = theme.palette.body
        heading = theme.palette.heading
        link = theme.palette.link
        textTertiary = theme.palette.textTertiary
        family = theme.fonts.reply
        monoFamily = theme.fonts.replyMono
    }

    func font(ofSize size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        FontFamily.nsFont(family, size: size, weight: weight)
    }

    func mono(ofSize size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        FontFamily.nsFont(monoFamily, size: size, weight: weight)
    }

    var bodyColor: NSColor { ink ? NSColor(hex: body) : .labelColor }
    var headingColor: NSColor { ink ? NSColor(hex: heading) : .labelColor }
    var secondaryColor: NSColor { ink ? NSColor(hex: body).withAlphaComponent(0.6) : .secondaryLabelColor }
    /// Label text: the theme's tertiary level, which meets WCAG AA on every surface (ADR 0168).
    var tertiaryColor: NSColor { ink ? NSColor(hex: textTertiary) : .tertiaryLabelColor }
    /// The horizontal rule: a line, not text, so it stays fainter than the labels.
    var ruleColor: NSColor { ink ? NSColor(hex: body).withAlphaComponent(0.38) : .tertiaryLabelColor }
    var linkColor: NSColor { ink ? NSColor(hex: link) : .linkColor }
    /// A wash: primary at a low opacity (visual-design.md, "Wash").
    func wash(_ opacity: CGFloat) -> NSColor { (darkInk ? NSColor.white : NSColor.black).withAlphaComponent(opacity) }
    /// The hairline under a table row (ADR 0087): its cells' bottom border.
    var tableRuleColor: NSColor { wash(0.12) }
}

extension NSAttributedString.Key {
    /// A code block: a card behind its lines. Value: the fence language, "" for none (drawn as a label).
    static let replyCodeBlock = NSAttributedString.Key("smolcode.replyCodeBlock")
    /// An inline `code` span: a chip behind it.
    static let replyInlineCode = NSAttributedString.Key("smolcode.replyInlineCode")
    /// A block quote: a bar on its leading edge.
    static let replyQuote = NSAttributedString.Key("smolcode.replyQuote")
    /// A thematic break: a hairline across the column.
    static let replyRule = NSAttributedString.Key("smolcode.replyRule")
    /// A table: a card behind its cells.
    static let replyTable = NSAttributedString.Key("smolcode.replyTable")
    /// The index of the `MarkdownBlock` a character belongs to: Copy rebuilds the selection's structure.
    static let replyBlock = NSAttributedString.Key("smolcode.replyBlock")
    /// A list item's marker ("•", "1.", "☐"), on its first character: drawn, not text, so it's neither
    /// selected nor copied (Copy writes the list structure instead).
    static let replyListMarker = NSAttributedString.Key("smolcode.replyListMarker")
}
