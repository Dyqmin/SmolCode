import AppCore
import AppKit
import Layouts
import Runners
import SwiftUI

/// The native composer, the main input (ADR 0027): a real Mac text view (spell check, dictation, Writing
/// Tools). Return sends, Shift-Return inserts a newline, Esc interrupts the running turn.
struct ComposerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var text = ""
    @State private var height: CGFloat = 22

    var body: some View {
        if let id = model.selectedSessionID {
            let runtime = model.runtime(for: id)
            let viewOnly = runtime == nil && model.activity.isRunning(id)
            VStack(alignment: .leading, spacing: theme.spacing.xs) {
                if let failure = runtime?.failure ?? model.processStatus.flatMap({ $0.hasPrefix("Couldn't") ? $0 : nil }) {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
                }
                if viewOnly {
                    Label("Running in another terminal. This Session is view-only here until it stops.", systemImage: "eye")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    HStack(alignment: .bottom, spacing: theme.spacing.s) {
                        ComposerTextView(text: $text, height: $height, placeholder: placeholder(runtime),
                                         onSubmit: submit, onEscape: { Task { await model.interrupt() } })
                            .frame(height: min(max(height, 22), 180))
                        if runtime?.isTurnActive == true {
                            Button { Task { await model.interrupt() } } label: { Image(systemName: "stop.fill") }
                                .help("Stop this turn (Esc)").accessibilityLabel("Stop")
                        }
                        Button(action: submit) { Image(systemName: "arrow.up") }
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .help("Send (Return)").accessibilityLabel("Send")
                    }
                    .padding(theme.spacing.s)
                    .background(.background, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
                }
            }
            .padding(.horizontal, theme.spacing.m)
            .padding(.bottom, theme.spacing.m)
            .padding(.top, theme.spacing.xs)
        }
    }

    private func placeholder(_ runtime: SessionRuntime?) -> String {
        switch runtime?.state {
        case .running?: "Claude is working… Esc stops"
        case .awaitingApproval?: "Claude is waiting for you"
        default: "Message Claude"
        }
    }

    private func submit() {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        text = ""
        Task { await model.send(prompt) }
    }
}

/// `NSTextView` in a scroll view, growing with its content.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String
    var onSubmit: () -> Void
    var onEscape: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = SubmittingTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isContinuousSpellCheckingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = .preferredFont(forTextStyle: .body)
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 2, height: 3)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.onSubmit = onSubmit
        textView.onEscape = onEscape
        textView.placeholder = placeholder
        textView.setAccessibilityLabel("Message")

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        context.coordinator.textView = textView
        DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        if tv.string != text { tv.string = text; context.coordinator.measure() }
        tv.onSubmit = onSubmit
        tv.onEscape = onEscape
        if tv.placeholder != placeholder { tv.placeholder = placeholder; tv.needsDisplay = true }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: SubmittingTextView?
        init(_ parent: ComposerTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            parent.text = tv.string
            measure()
        }

        func measure() {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let h = lm.usedRect(for: tc).height + tv.textContainerInset.height * 2
            if abs(h - parent.height) > 0.5 { parent.height = h }
        }
    }
}

final class SubmittingTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onEscape: (() -> Void)?
    var placeholder = ""

    override func keyDown(with event: NSEvent) {
        let returnKey = event.keyCode == 36 || event.keyCode == 76
        if returnKey, !event.modifierFlags.contains(.shift), !event.modifierFlags.contains(.option), !hasMarkedText() {
            onSubmit?()
            return
        }
        if event.keyCode == 53, !hasMarkedText() {  // Esc
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.placeholderTextColor, .font: font ?? .systemFont(ofSize: 13)]
        NSAttributedString(string: placeholder, attributes: attrs)
            .draw(at: NSPoint(x: textContainerInset.width + 5, y: textContainerInset.height))
    }
}
