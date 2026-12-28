import AppKit

/// Copy, and Run for a shell block, at the top right of the code card under the pointer (ADR 0152). A subview of the reply's
/// text view, whose text and actions it uses.
final class ReplyCodeButtons: NSStackView {
    private var hovered: NSRange?
    private var run: NSButton?
    private var reply: ReplyNSTextView? { superview as? ReplyNSTextView }

    init() {
        super.init(frame: .zero)
        let run = button("play", "Run in the Session's folder", #selector(runCode))
        self.run = run
        addArrangedSubview(run)
        addArrangedSubview(button("doc.on.doc", "Copy", #selector(copyCode)))
        spacing = 2  // raw: AppKit view, the two icons sit close
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("made in code") }

    static let shellLabels: Set<String> = ["bash", "sh", "zsh", "shell", "console", "fish"]

    /// On the card of the code at `range`. `runs`: a command can be run here.
    func show(on range: NSRange, label: String, rect: NSRect, inset: CGFloat, runs: Bool) {
        hovered = range
        run?.isHidden = !(runs && Self.shellLabels.contains(label.lowercased()))
        let size = fittingSize
        frame = NSRect(x: rect.maxX - size.width - inset, y: rect.minY + inset, width: size.width, height: size.height)
        isHidden = false
    }

    func hide() {
        hovered = nil
        if !isHidden { isHidden = true }
    }

    private func button(_ symbol: String, _ help: String, _ action: Selector) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: help) ?? NSImage(), target: self, action: action)
        b.isBordered = false
        b.bezelStyle = .accessoryBarAction
        b.contentTintColor = .secondaryLabelColor
        b.toolTip = help
        b.setAccessibilityLabel(help)
        return b
    }

    private var code: String? {
        guard let hovered, let storage = reply?.textStorage, NSMaxRange(hovered) <= storage.length else { return nil }
        let text = (storage.string as NSString).substring(with: hovered).trimmingCharacters(in: .newlines)
        return text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : text
    }

    @objc private func copyCode() {
        guard let code else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
    }

    @objc private func runCode() {
        guard let code else { return }
        reply?.quoteActions.runShell?(code)
    }
}
