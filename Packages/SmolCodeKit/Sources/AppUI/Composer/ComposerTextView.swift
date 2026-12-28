import AppCore
import AppKit
import Layouts
import Runners
import SwiftUI

enum ComposerKey { case up, down, enter, tab, shiftTab, escape, backspaceOnEmpty, history }

/// `NSTextView` in a scroll view, growing with its content.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String
    /// Shell mode types in the monospaced font (ADR 0068).
    var monospaced = false
    /// A change makes the text field first responder again (`ComposerView.focusRequest`).
    var focusRequest = 0
    /// The Session's folder: `@path` mentions of its files show as tokens (ADR 0141).
    var folder: String?
    /// A file token's click or menu item: its `@path` and the action.
    var onFileAction: (String, FileMentionAction) -> Void = { _, _ in }
    /// Returns true when the key was handled (layered keys live in ComposerView).
    var onKey: (ComposerKey) -> Bool
    /// Images pasted or dropped into the field (ADR 0170); nil leaves them to the text view.
    var onImages: (([PromptImage]) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = SubmittingTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isContinuousSpellCheckingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        // Chrome type at a step below prose, like the design's field (ADR 0100).
        textView.font = .ui(size: Theme.current.type.secondary)
        textView.textColor = ThemeText.color(.primary)
        textView.insertionPointColor = ThemeText.color(.primary)
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 2, height: 3)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.onKey = onKey
        textView.onImages = onImages
        textView.placeholder = placeholder
        textView.setAccessibilityLabel("Message")

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        // A scroller only once the text outgrows the field's 180 pt cap (measure() switches it); a legacy
        // scroller would otherwise show a knob in a one-line field.
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        context.coordinator.textView = textView
        DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        return scroll
    }

    /// The width it's given, at the height `measure()` found (the field's frame caps it). Without this, SwiftUI sized
    /// the scroll view through Auto Layout on every layout pass, every frame of a window resize.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 10, height: proposal.height ?? height)  // raw: 10, SwiftUI's own fallback width
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        if context.coordinator.plainText != text {
            // Mentions of files become tokens (ADR 0141); typed text stays plain until it is set from outside.
            tv.textStorage?.setAttributedString(FileMentions.attributed(text, root: folder, attributes: tv.baseAttributes))
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            tv.typingAttributes = tv.baseAttributes
            // Text set from outside (dictation, a prefill, history): measure after this update. Changing the
            // height binding during `updateNSView` is dropped by SwiftUI, which left the field one line tall.
            let coordinator = context.coordinator
            DispatchQueue.main.async { coordinator.measure() }
        }
        tv.onKey = onKey
        tv.onImages = onImages
        tv.onFileAction = onFileAction
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            // Next turn: the view that had the keyboard (the history panel's field) is gone by then.
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
        if tv.placeholder != placeholder { tv.placeholder = placeholder; tv.needsDisplay = true }
        let size = Theme.current.type.secondary
        let font: NSFont = monospaced ? .uiMono(size: size) : .ui(size: size)
        if tv.font != font { tv.font = font; tv.typingAttributes[.font] = font }
    }

    @MainActor static func baseAttributes(font: NSFont?) -> [NSAttributedString.Key: Any] {
        [.font: font ?? .ui(size: Theme.current.type.secondary), .foregroundColor: ThemeText.color(.primary)]
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: SubmittingTextView?
        var focusRequest: Int
        init(_ parent: ComposerTextView) {
            self.parent = parent
            focusRequest = parent.focusRequest
        }

        /// The message as typed: file tokens as their `@path`.
        var plainText: String {
            guard let storage = textView?.textStorage else { return "" }
            return FileMentions.plain(storage)
        }

        func textDidChange(_ notification: Notification) {
            parent.text = plainText
            measure()
        }

        /// Text typed after a token must not take its attributes (the attachment, its tooltip).
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = textView, FileMentions.tokenKeys.contains(where: { tv.typingAttributes[$0] != nil }) else { return }
            tv.typingAttributes = tv.baseAttributes
        }


        func measure() {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let h = lm.usedRect(for: tc).height + tv.textContainerInset.height * 2
            if abs(h - parent.height) > 0.5 { parent.height = h }
            tv.enclosingScrollView?.hasVerticalScroller = h > 180
        }
    }
}

final class SubmittingTextView: MentionTextView {
    var onKey: ((ComposerKey) -> Bool)?
    var placeholder = ""
    /// Images pasted or dropped (ADR 0170). Without a handler they're left to the text view.
    var onImages: (([PromptImage]) -> Void)?

    override func paste(_ sender: Any?) {
        if let onImages, ImageFiles.hasImages(.general) {
            let images = ImageFiles.images(from: .general)
            if !images.isEmpty { return onImages(images) }
        }
        super.paste(sender)
    }

    /// A plain-text view turns Paste off when the clipboard holds no text, so an image alone (a screenshot) never
    /// reached `paste(_:)`.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), onImages != nil, ImageFiles.hasImages(.general) { return true }
        return super.validateUserInterfaceItem(item)
    }

    /// Image data as well as files can be dropped (ADR 0170).
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [.png, .tiff].filter { !super.acceptableDragTypes.contains($0) }
    }

    private func takesImages(_ info: any NSDraggingInfo) -> Bool {
        onImages != nil && ImageFiles.hasImages(info.draggingPasteboard)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        takesImages(sender) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        takesImages(sender) ? .copy : super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if takesImages(sender), let onImages {
            let images = ImageFiles.images(from: sender.draggingPasteboard)
            if !images.isEmpty { onImages(images); return true }
        }
        return super.performDragOperation(sender)
    }

    var baseAttributes: [NSAttributedString.Key: Any] { ComposerTextView.baseAttributes(font: font) }

    override func keyDown(with event: NSEvent) {
        guard !hasMarkedText() else { return super.keyDown(with: event) }  // input methods first
        let mods = event.modifierFlags.intersection([.shift, .option, .command, .control])
        let key: ComposerKey? = switch event.keyCode {
        case 36 where mods.isEmpty: .enter
        case 76 where mods.isEmpty: .enter
        case 48 where mods.isEmpty: .tab
        case 48 where mods == .shift: .shiftTab  // ⇧⇥ cycles the permission mode (ADR 0103)
        case 53: .escape
        case 126 where mods.isEmpty: .up
        case 125 where mods.isEmpty: .down
        case 51 where string.isEmpty: .backspaceOnEmpty
        case 15 where mods == .control: .history  // ⌃R
        default: nil
        }
        if let key, onKey?(key) == true { return }
        // ⌃V pastes, like ⌘V, as in Claude Code's TUI (where it's the image paste); AppKit's is "page down".
        if mods == .control, event.charactersIgnoringModifiers?.lowercased() == "v" { return paste(nil) }
        // Unhandled Tab/arrows keep their text-view meaning; Return without a handler inserts a newline.
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: ThemeText.color(.tertiary), .font: font ?? .systemFont(ofSize: 13)]
        NSAttributedString(string: placeholder, attributes: attrs)
            .draw(at: NSPoint(x: textContainerInset.width + 5, y: textContainerInset.height))
    }
}
