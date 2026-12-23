import AppCore
import AppKit
import SwiftTerm
import SwiftUI

/// Shows a Runner's terminal. The UI uses it only for Runners whose `capabilities` contain
/// `.embeddedTerminal` (for any other Runner it stays empty).
///
/// The terminal view belongs to the Runner, not to SwiftUI: this representable only reparents it into its
/// container, so scrollback and state survive view recreation and transcript ↔ terminal toggling. Hosting
/// it focuses the terminal.
public struct TerminalSurface: NSViewRepresentable {
    public let runner: any SessionRunner

    public init(runner: any SessionRunner) { self.runner = runner }

    public func makeNSView(context: Context) -> TerminalContainerView { TerminalContainerView() }

    public func updateNSView(_ container: TerminalContainerView, context: Context) {
        container.host((runner as? EmbeddedTerminalRunner)?.terminalView)
    }

    public static func dismantleNSView(_ container: TerminalContainerView, coordinator: ()) {
        container.host(nil)
    }
}

/// The SwiftUI-owned container a Runner's terminal view is moved into. While it shows a terminal in a
/// window, it routes keys: with the terminal focused, every Ctrl and Esc key goes to the TUI (before menus,
/// SwiftUI shortcuts or the window's key-view loop see it); ⌘ keys go to the app menu as usual.
public final class TerminalContainerView: NSView {
    private(set) weak var hosted: TerminalView?
    private var keyMonitor: Any?
    /// Whether the terminal gets the keyboard when it's hosted; asked once it's in a window.
    var takesFocus: () -> Bool = { true }
    /// Called (after the current layout) when the hosted terminal has a size.
    var onSized: (() -> Void)?

    func host(_ view: TerminalView?) {
        guard view !== hosted || view?.superview !== self else { return }
        if let hosted, hosted.superview === self { hosted.removeFromSuperview() }
        hosted = view
        guard let view else { return }
        view.removeFromSuperview() // from a container SwiftUI hasn't dismantled yet
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        focusIfPossible()
        reportSize()
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        reportSize()
    }

    private func reportSize() {
        guard onSized != nil, hosted != nil, bounds.width > 0, bounds.height > 0 else { return }
        DispatchQueue.main.async { [weak self] in self?.onSized?() }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        } else {
            installKeyMonitor()
            focusIfPossible()
        }
    }

    private func focusIfPossible() {
        guard let hosted, hosted.superview === self, let window, takesFocus() else { return }
        DispatchQueue.main.async { [weak window, weak hosted] in
            guard let window, let hosted, hosted.window === window else { return }
            window.makeFirstResponder(hosted)
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Local monitors run on the main thread.
            nonisolated(unsafe) let event = event
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, let hosted = self.hosted, hosted.superview === self,
                      let window = hosted.window, event.window === window, window.firstResponder === hosted,
                      KeyRouting.goesToTerminal(event.modifierFlags, keyCode: event.keyCode) else { return false }
                hosted.keyDown(with: event)
                return true
            }
            return consumed ? nil : event
        }
    }

    isolated deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }
}

/// Key routing for a focused terminal (docs/product/principles.md, "Native feel").
public enum KeyRouting {
    /// Esc's virtual key code.
    public static let escapeKeyCode: UInt16 = 53

    /// True for every Ctrl key and Esc without ⌘: they go straight to the TUI. ⌘ keys belong to the app.
    public static func goesToTerminal(_ modifiers: NSEvent.ModifierFlags, keyCode: UInt16) -> Bool {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) { return false }
        return flags.contains(.control) || keyCode == escapeKeyCode
    }
}

/// The terminal view's delegate: forwards input, size changes and the TUI's program status (OSC 7501, which
/// SwiftTerm parses and answers) to the Runner. Never reads output.
@MainActor
final class TerminalBridge: TerminalViewDelegate {
    var onInput: ([UInt8]) -> Void = { _ in }
    var onResize: (UInt16, UInt16) -> Void = { _, _ in }
    /// The root record's state (nil when there is none), on every change. Updates may be coalesced.
    var onProgramStatus: (TerminalProgramStatusState?) -> Void = { _ in }
    private(set) var columns: UInt16 = 80
    private(set) var rows: UInt16 = 24

    func send(source: TerminalView, data: ArraySlice<UInt8>) { onInput(Array(data)) }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard newCols > 0, newRows > 0 else { return }
        columns = UInt16(clamping: newCols)
        rows = UInt16(clamping: newRows)
        onResize(columns, rows)
    }

    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) {
        onProgramStatus(records.first { $0.id.isEmpty }?.state)
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        guard let text = String(data: content, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func clipboardRead(source: TerminalView) -> Data? {
        NSPasteboard.general.string(forType: .string)?.data(using: .utf8)
    }

    /// ⌘-click on a link: only web links open.
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        guard let url = URL(string: request.link), ["http", "https"].contains(url.scheme?.lowercased()) else { return }
        NSWorkspace.shared.open(url)
    }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    /// Calm: no sound.
    func bell(source: TerminalView) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func kittyClipboardCapabilities(source: TerminalView) -> KittyClipboardCapabilities { [] }
    func kittyClipboardAvailableMimeTypes(source: TerminalView, location: KittyClipboardLocation) -> [String]? { nil }
    func kittyClipboardRead(source: TerminalView, location: KittyClipboardLocation,
                            mimeType: String) -> KittyClipboardReadResult? { nil }
    func kittyClipboardWrite(source: TerminalView, location: KittyClipboardLocation,
                             content: KittyClipboardWriteContent) -> KittyClipboardWriteResult { .unsupported }
    func kittyClipboardRequestPermission(source: TerminalView,
                                         request: KittyClipboardPermissionRequest) -> KittyClipboardPermissionResult { .deny }
}
