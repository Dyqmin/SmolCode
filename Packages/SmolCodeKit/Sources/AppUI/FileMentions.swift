import AppKit
import Layouts
import ReadModel
import SwiftUI

/// Files attached from the Files panel (ADR 0141). The message carries them as `@path` mentions, the desktop app's
/// format; the composer draws each mention of a file that exists as a token (its icon and name), which a click
/// opens in the Files panel. The composer's text stays the plain message: tokens turn back into `@path`.
enum FileMentions {
    /// `@path` up to the next whitespace. Not only after whitespace: "this file@path" was read as a mention too
    /// (seen 2026-12-09), and a match only counts when it names a file.
    private static let mention = try! NSRegularExpression(pattern: #"@(\S+)"#)

    /// A piece of a message: plain text, or a mention of a file (its `@path` as written).
    enum Segment: Equatable { case text(String), file(String) }

    /// The text split at every `@path` naming a file (relative to `root`, or absolute). Punctuation right after
    /// the path (`@a.ts,` `@a.ts?`) stays text.
    static func segments(_ text: String, root: String?) -> [Segment] {
        let ns = text as NSString
        var out: [Segment] = []
        var cursor = 0
        for match in mention.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var path = ns.substring(with: match.range(at: 1))
            while !path.isEmpty, !isFile(path, root: root), let last = path.last, ".,;:!?)]}'\"".contains(last) {
                path.removeLast()
            }
            guard !path.isEmpty, isFile(path, root: root) else { continue }
            if match.range.location > cursor {
                out.append(.text(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))))
            }
            out.append(.file(path))
            cursor = match.range.location + 1 + (path as NSString).length
        }
        if cursor < ns.length { out.append(.text(ns.substring(from: cursor))) }
        return out
    }

    /// The text with every file mention as a token.
    @MainActor static func attributed(_ text: String, root: String?, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let font = attributes[.font] as? NSFont ?? .systemFont(ofSize: NSFont.systemFontSize)
        for segment in segments(text, root: root) {
            switch segment {
            case .text(let t):
                result.append(NSAttributedString(string: t, attributes: attributes))
            case .file(let path):
                let token = NSMutableAttributedString(attachment: FileMentionAttachment(path: path, font: font))
                token.addAttributes(attributes, range: NSRange(location: 0, length: token.length))
                token.addAttributes([.toolTip: path + "\nClick to open", .cursor: NSCursor.pointingHand],
                                    range: NSRange(location: 0, length: token.length))
                result.append(token)
            }
        }
        return result
    }

    /// The plain message: each token as its `@path` again.
    static func plain(_ text: NSAttributedString) -> String {
        var out = ""
        let ns = text.string as NSString
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let mention = value as? FileMentionAttachment {
                out += String(repeating: "@" + mention.path, count: range.length)
            } else {
                out += ns.substring(with: range)
            }
        }
        return out
    }

    /// Attributes a token adds, which text typed after it must not take.
    static let tokenKeys: [NSAttributedString.Key] = [.attachment, .toolTip, .cursor]

    /// The mention's file, absolute.
    static func absolute(_ path: String, root: String?) -> String? {
        if path.hasPrefix("/") { return path }
        return root.map { ($0 as NSString).appendingPathComponent(path) }
    }

    private static func isFile(_ path: String, root: String?) -> Bool {
        guard let full = absolute(path, root: root) else { return false }
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: full, isDirectory: &isFolder) && !isFolder.boolValue
    }
}

/// A file mention in a text view: the `@path` it stands for, drawn by `FileMentionCell`.
final class FileMentionAttachment: NSTextAttachment {
    let path: String

    @MainActor init(path: String, font: NSFont) {
        self.path = path
        super.init(data: nil, ofType: nil)
        attachmentCell = FileMentionCell(path: path, font: font)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @MainActor var cell: FileMentionCell? { attachmentCell as? FileMentionCell }
}

/// The token: the file-type icon and the file's name in the accent color, on a light accent wash, like a
/// command's Chip; the wash deepens under the pointer. Sits on the text's baseline and is as tall as its line.
final class FileMentionCell: NSTextAttachmentCell {
    private let name: String
    private let textFont: NSFont
    private let inset: CGFloat
    private let gap: CGFloat
    /// Under the pointer (`MentionTextView`).
    @MainActor var hovered = false

    @MainActor init(path: String, font: NSFont) {
        name = (path as NSString).lastPathComponent
        textFont = font
        inset = Theme.current.spacing.xs
        gap = Theme.current.spacing.xxs
        super.init(textCell: "")
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private static let iconSide: CGFloat = 16  // raw: the file icons' own size (FileIcons)
    private static let maxNameWidth: CGFloat = 240  // raw: a long name truncates in the middle past this

    private var label: NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        return NSAttributedString(string: name, attributes: [
            .font: textFont, .foregroundColor: Self.accent, .paragraphStyle: style,
        ])
    }

    private var nameWidth: CGFloat { min(ceil(label.size().width), Self.maxNameWidth) }
    private var lineHeight: CGFloat { ceil(textFont.ascender - textFont.descender) }

    override nonisolated func cellSize() -> NSSize {
        MainActor.assumeIsolated {
            NSSize(width: inset * 2 + Self.iconSide + gap + nameWidth, height: max(lineHeight, Self.iconSide))
        }
    }

    override nonisolated func cellBaselineOffset() -> NSPoint {
        MainActor.assumeIsolated {
            // The cell's bottom under the baseline by the font's descent, centered when the icon is taller.
            NSPoint(x: 0, y: textFont.descender - max(0, Self.iconSide - lineHeight) / 2)
        }
    }

    /// The text view tracks the mouse: a click opens the file, a drag selects text (`MentionTextView`).
    override nonisolated func wantsToTrackMouse() -> Bool { false }

    override nonisolated func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        MainActor.assumeIsolated {
            Self.accent.withAlphaComponent(hovered ? 0.28 : 0.15).setFill()
            NSBezierPath(roundedRect: cellFrame, xRadius: cellFrame.height / 2, yRadius: cellFrame.height / 2).fill()
            let dark = controlView?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let icon = FileIcons.image(for: name, dark: dark)
            let iconRect = NSRect(x: cellFrame.minX + inset, y: cellFrame.midY - Self.iconSide / 2,
                                  width: Self.iconSide, height: Self.iconSide)
            icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            let textHeight = lineHeight
            label.draw(with: NSRect(x: iconRect.maxX + gap, y: cellFrame.midY - textHeight / 2,
                                    width: nameWidth, height: textHeight),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    override nonisolated func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex: Int) {
        draw(withFrame: cellFrame, in: controlView)
    }

    @MainActor private static var accent: NSColor { NSColor(Theme.current.palette.accentColor) }
}

/// What a file token's or file link's right-click menu does, like the tree's menu.
enum FileMentionAction { case open, reveal, copyPath, copyRelativePath }

extension FileMentionAction {
    /// The menu items for a file: Open, Reveal in Finder, Copy Path, Copy Relative Path.
    @MainActor static func menuItems(_ run: @escaping (FileMentionAction) -> Void) -> [NSMenuItem] {
        [
            ClosureMenuItem(title: "Open") { run(.open) },
            ClosureMenuItem(title: "Reveal in Finder") { run(.reveal) },
            .separator(),
            ClosureMenuItem(title: "Copy Path") { run(.copyPath) },
            ClosureMenuItem(title: "Copy Relative Path") { run(.copyRelativePath) },
        ]
    }
}

/// A text view with file tokens (ADR 0141): the pointer is a hand over a token and its wash deepens; a click
/// (no drag) opens the file, a drag selects text as anywhere else; right-click offers the file's menu first; copy
/// gives each token as its `@path`. The composer's field and a sent prompt's text are both one.
class MentionTextView: NSTextView {
    /// A token's file: an action on it (its `@path` as written).
    var onFileAction: ((String, FileMentionAction) -> Void)?
    private var hovered: (cell: FileMentionCell, range: NSRange)?
    private var tracking: NSTrackingArea?

    /// The token under the pointer, if any.
    func mention(at event: NSEvent) -> (attachment: FileMentionAttachment, range: NSRange)? {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        let inContainer = NSPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let glyph = lm.glyphIndex(for: inContainer, in: tc, fractionOfDistanceThroughGlyph: &fraction)
        guard lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc).contains(inContainer) else { return nil }
        let char = lm.characterIndexForGlyph(at: glyph)
        guard char < storage.length,
              let attachment = storage.attribute(.attachment, at: char, effectiveRange: nil) as? FileMentionAttachment
        else { return nil }
        return (attachment, NSRange(location: char, length: 1))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        setHovered(mention(at: event))
        if hovered != nil { NSCursor.pointingHand.set() }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setHovered(nil)
    }

    private func setHovered(_ new: (attachment: FileMentionAttachment, range: NSRange)?) {
        let cell = new?.attachment.cell
        guard cell !== hovered?.cell else { return }
        if let old = hovered {
            old.cell.hovered = false
            layoutManager?.invalidateDisplay(forCharacterRange: old.range)
        }
        hovered = nil
        if let new, let cell {
            cell.hovered = true
            hovered = (cell, new.range)
            layoutManager?.invalidateDisplay(forCharacterRange: new.range)
        }
    }

    /// The cell shows another row: nothing of the one before stays but the view.
    func startRow() {
        endSelection()
        setHovered(nil)
    }

    /// NSTextView tracks the press itself (selecting while dragging) and returns at mouse-up: a single click that
    /// didn't move opens the token's file.
    override func mouseDown(with event: NSEvent) {
        let hit = event.clickCount == 1 ? mention(at: event) : nil
        super.mouseDown(with: event)
        guard let hit, let up = NSApp.currentEvent, up.type == .leftMouseUp else { return }
        let dx = up.locationInWindow.x - event.locationInWindow.x, dy = up.locationInWindow.y - event.locationInWindow.y
        guard dx * dx + dy * dy < 16 else { return }  // raw: moved under 4 pt, a click and not a drag
        onFileAction?(hit.attachment.path, .open)
    }

    /// The file's items first when right-clicking a token.
    func fileMenuItems(for event: NSEvent) -> [NSMenuItem] {
        guard let path = mention(at: event)?.attachment.path, let onFileAction else { return [] }
        return FileMentionAction.menuItems { onFileAction(path, $0) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let items = fileMenuItems(for: event)
        if !items.isEmpty {
            for (i, item) in (items + [.separator()]).enumerated() { menu.insertItem(item, at: i) }
        }
        return menu
    }

    /// Only plain text leaves the view: rich copies would carry the token's attachment.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    /// Copy, cut and drag give the plain text: a file token as its `@path`.
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let storage = textStorage else { return super.writeSelection(to: pboard, type: type) }
        let text = selectedRanges.map { FileMentions.plain(storage.attributedSubstring(from: $0.rangeValue)) }
        return pboard.setString(text.joined(separator: "\n"), forType: .string)
    }
}

extension AppModel {
    /// A file token's action (ADR 0141), its path as written (relative to the Session's folder, or absolute).
    /// Open: in the Files panel when in the folder (a folder there is revealed in Finder), else the default app.
    func perform(_ action: FileMentionAction, onMention path: String, line: Int? = nil) {
        let root = selectedSessionFolder?.path
        guard let full = FileMentions.absolute(path, root: root).map({ ($0 as NSString).standardizingPath }) else { return }
        let relative = root.flatMap { RelativePath.of(full, in: $0) }
        switch action {
        case .open:
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: full, isDirectory: &isFolder) else { return }
            if isFolder.boolValue {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: full)])
            } else if let relative {
                showFile(relative, line: line)
            } else {
                NSWorkspace.shared.open(URL(fileURLWithPath: full))
            }
        case .reveal:
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: full)])
        case .copyPath, .copyRelativePath:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(action == .copyPath ? full : relative ?? full, forType: .string)
        }
    }

    /// A link in a reply that names a file or folder in the Session's folder (ADR 0141): Claude writes
    /// `[name](path)`, the path relative or absolute, maybe with `#L12`. Nil for web links and anything else.
    func linkedFile(_ url: URL) -> (path: String, line: Int?)? {
        guard url.scheme == nil || url.scheme == "file", let root = selectedSessionFolder?.path else { return nil }
        let path = url.path(percentEncoded: false)
        guard !path.isEmpty, let full = FileMentions.absolute(path, root: root).map({ ($0 as NSString).standardizingPath }),
              RelativePath.of(full, in: root) != nil, FileManager.default.fileExists(atPath: full) else { return nil }
        let line = url.fragment.flatMap { f in f.hasPrefix("L") ? Int(f.dropFirst().prefix { $0.isNumber }) : nil }
        return (path, line)
    }

    /// A click on a reply's link: true when it named a file in the folder and was opened.
    func openLinkedFile(_ url: URL) -> Bool {
        if openSessionLink(url) { return true }
        guard let file = linkedFile(url) else { return false }
        perform(.open, onMention: file.path, line: file.line)
        return true
    }
}

/// A sent prompt's message (ADR 0141): read-only, selectable AppKit text, so file mentions are tokens like the
/// composer's (hand pointer, click opens, right-click menu) and copy gives their `@path`. As wide as its text,
/// up to the width offered, like the `Text` it replaces.
struct PromptTextView: NSViewRepresentable {
    let text: String
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model: AppModel?
    /// In the transcript's offscreen sizer only the size counts: the view is never drawn.
    @Environment(\.transcriptMeasuring) private var measuring
    @Environment(\.transcriptRow) private var transcriptRow

    final class Coordinator {
        weak var shown: PromptTextCache.Entry?
        var transcriptRow: ByteOffset?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PromptNSTextView { PromptNSTextView() }

    private var entry: PromptTextCache.Entry {
        PromptTextCache.entry(text, size: theme.type.prose, lineSpacing: theme.type.proseLineSpacing - 2,
                              color: ThemeText.color(.primary, in: theme), root: model?.selectedSessionFolder?.path)
    }

    func updateNSView(_ view: PromptNSTextView, context: Context) {
        guard !measuring else { return }
        view.onFileAction = { [weak model] path, action in model?.perform(action, onMention: path) }
        let entry = self.entry
        if context.coordinator.transcriptRow != transcriptRow { view.startRow() }
        context.coordinator.transcriptRow = transcriptRow
        guard context.coordinator.shown !== entry else { return }
        context.coordinator.shown = entry
        view.textStorage?.setAttributedString(entry.text)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PromptNSTextView, context: Context) -> CGSize? {
        PromptTextCache.size(entry, width: proposal.width ?? theme.readableWidth)
    }
}

/// Sent prompts' text, built and measured without a view (like `ReplyTextCache`): the transcript's sizer and the rows
/// ask for a prompt's size again and again, and each ask built a text view or a copy of one (a millisecond a prompt).
@MainActor
enum PromptTextCache {
    final class Entry {
        let text: NSAttributedString
        var sizes: [CGFloat: CGSize] = [:]
        init(_ text: NSAttributedString) { self.text = text }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let c = NSCache<NSString, Entry>()
        c.countLimit = 400
        return c
    }()

    static func entry(_ text: String, size: CGFloat, lineSpacing: CGFloat, color: NSColor, root: String?) -> Entry {
        let key = "\(size)|\(lineSpacing)|\(color)|\(root ?? "")|\(text)" as NSString
        if let e = cache.object(forKey: key) { return e }
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.reply(size: size), .foregroundColor: color, .paragraphStyle: style]
        let e = Entry(FileMentions.attributed(text, root: root, attributes: attributes))
        cache.setObject(e, forKey: key)
        return e
    }

    /// The text's size laid out at most `width` wide: its widest line, not the whole width.
    static func size(_ e: Entry, width: CGFloat) -> CGSize {
        if let s = e.sizes[width] { return s }
        guard !ReplyTextCache.isTooNarrow(width) else { return CGSize(width: width, height: 0) }
        let storage = NSTextStorage(attributedString: e.text)
        let layout = NSLayoutManager()  // TextKit 1, like the view: the tokens are attachment cells
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        let s = CGSize(width: min(ceil(used.width), width), height: ceil(used.height))
        e.sizes[width] = s
        return s
    }
}

final class PromptNSTextView: MentionTextView {
    convenience init() {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()  // TextKit 1: the tokens are attachment cells
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        isRichText = true
        drawsBackground = false
        textContainerInset = .zero
        isVerticallyResizable = false
        isHorizontallyResizable = false
        usesFindBar = false
        setAccessibilityRole(.staticText)
    }

    /// A text view that changes size scrolls to its selection (`ReplyNSTextView.setFrameSize`): a prompt just coming into view
    /// moved the transcript under the user.
    private var resizing = false
    override func setFrameSize(_ newSize: NSSize) {
        let was = resizing  // it resizes itself again meanwhile
        resizing = true
        super.setFrameSize(newSize)
        resizing = was
    }

    override func scrollToVisible(_ rect: NSRect) -> Bool { resizing ? false : super.scrollToVisible(rect) }

    /// Read-only: the file's items over a token, then Copy and Select All.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let items = fileMenuItems(for: event)
        for item in items { menu.addItem(item) }
        if !items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        return menu
    }

    /// A click elsewhere in the transcript clears this selection, as in a reply.
    override func resignFirstResponder() -> Bool {
        setSelectedRange(NSRange(location: selectedRange().location, length: 0))
        return super.resignFirstResponder()
    }
}
