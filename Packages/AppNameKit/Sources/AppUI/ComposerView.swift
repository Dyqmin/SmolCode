import AppCore
import AppKit
import CommandSystem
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
    /// The accepted command, shown as a Chip left of the text view (commands.md, "The Chip").
    @State private var chip: CommandEntry?
    @State private var pickerDismissed = false
    @State private var picker: PickerModel?
    @Namespace private var glass

    var body: some View {
        if let id = model.selectedSessionID, !(model.showsTerminal && model.terminal(for: id)?.isProcessRunning == true) {
            let runtime = model.runtime(for: id)
            let viewOnly = runtime == nil && model.activity.isRunning(id) && model.terminal(for: id) == nil
            GlassEffectContainer(spacing: theme.spacing.s) {
                VStack(alignment: .leading, spacing: theme.spacing.s) {
                    if let failure = runtime?.failure {
                        Label(failure, systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(TintedIconLabelStyle(tint: .red)).font(.callout)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .glassEffect(.regular, in: .rect(cornerRadius: theme.radius.large, style: .continuous))
                    }
                    if viewOnly {
                        Label("Running in another terminal. This Session is view-only here until it stops.", systemImage: "eye")
                            .font(.callout).foregroundStyle(.secondary)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .glassEffect(.regular, in: .rect(cornerRadius: theme.radius.large, style: .continuous))
                    } else {
                        field(runtime).glassEffectID("composer", in: glass)
                            // The Picker floats above the field (its bottom 8 pt over the field's top), so opening
                            // it doesn't change the composer's height or move the transcript.
                            .overlay(alignment: .topLeading) {
                                if pickerOpen, let picker {
                                    let h = min(CGFloat(picker.rows.count) * 44 + 16, 300)
                                    PickerListView(model: picker)
                                        .frame(width: 460, height: h)
                                        .glassEffect(.regular, in: .rect(cornerRadius: theme.radius.large, style: .continuous))
                                        .glassEffectID("picker", in: glass)
                                        .offset(y: -(h + 8))
                                        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .bottomLeading)))
                                }
                            }
                    }
                }
            }
            .readableColumn(theme)
            .padding(.bottom, theme.spacing.m)
            .padding(.top, theme.spacing.xs)
            .animation(theme.spring.animation(reduceMotion: model.motion.reduceMotion), value: pickerOpen)
            .onChange(of: text) { _, new in textChanged(new) }
            .onAppear { makePicker() }
        }
    }

    private func field(_ runtime: SessionRuntime?) -> some View {
        HStack(alignment: .bottom, spacing: theme.spacing.s) {
            if let chip {
                Text("/" + chip.name)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.15), in: Capsule(style: .continuous))
                    .padding(.bottom, 2)
                    .accessibilityLabel("Command \(chip.name)")
                    .transition(.scale(scale: 0.9, anchor: .leading).combined(with: .opacity))
            }
            ComposerTextView(text: $text, height: $height, placeholder: placeholder(runtime), onKey: handleKey)
                .frame(height: min(max(height, 22), 180))
            ContextMeterView().padding(.bottom, 7)
            if runtime?.isTurnActive == true {
                Button { Task { await model.interrupt() } } label: { Image(systemName: "stop.fill") }
                    .buttonStyle(.washCircle)
                    .help("Stop this turn (Esc)").accessibilityLabel("Stop")
            }
            Button(action: submit) { Image(systemName: "arrow.up") }
                .buttonStyle(.washCircleProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(chip == nil && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Send (Return)").accessibilityLabel("Send")
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: theme.radius.large, style: .continuous))
    }

    private var pickerOpen: Bool {
        chip == nil && SlashCommandRules.query(for: text, dismissed: pickerDismissed) != nil && !(picker?.rows.isEmpty ?? true)
    }

    private func makePicker() {
        guard picker == nil else { return }
        let commands = model.commands
        picker = PickerModel(placeholder: "Commands", source: { commands.pickerEntries() }, recency: { commands.recency }) { entry in
            accept(entry.id)
        }
    }

    private func placeholder(_ runtime: SessionRuntime?) -> String {
        if let chip, text.isEmpty { return chip.argumentHint ?? chip.summary ?? "" }
        switch runtime?.state {
        case .running?: return "Claude is working… Esc stops"
        case .awaitingApproval?: return "Claude is waiting for you"
        default: return "Message Claude, or / for commands"
        }
    }

    private func textChanged(_ new: String) {
        if pickerDismissed, !SlashCommandRules.dismissalStillApplies(to: new) { pickerDismissed = false }
        if let q = SlashCommandRules.query(for: new, dismissed: pickerDismissed) {
            picker?.refresh()
            picker?.query = q
        }
    }

    private func accept(_ entryID: String) {
        guard let entry = model.commands.entry(id: entryID) else { return }
        model.motion.animate { chip = entry }
        text = ""
    }

    /// Layered keys: with the Picker open, arrows move, Return/Tab accept, Esc closes it. Otherwise Return
    /// sends, Esc interrupts, and Backspace in an empty field turns the Chip back into text.
    private func handleKey(_ key: ComposerKey) -> Bool {
        if pickerOpen, let picker {
            switch key {
            case .up: picker.move(-1); return true
            case .down: picker.move(1); return true
            case .enter, .tab: picker.chooseHighlighted(); return true
            case .escape: pickerDismissed = true; return true
            case .backspaceOnEmpty: return false
            }
        }
        switch key {
        case .enter: submit(); return true
        case .escape: Task { await model.interrupt() }; return true
        case .backspaceOnEmpty:
            guard let chip else { return false }
            model.motion.animate { self.chip = nil }
            text = "/" + chip.name
            pickerDismissed = true
            return true
        default: return false
        }
    }

    private func submit() {
        let args = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let chip {
            self.chip = nil
            text = ""
            Task { await model.run(chip, args: args) }
            return
        }
        guard !args.isEmpty else { return }
        text = ""
        pickerDismissed = false
        Task { await model.sendTyped(args) }
    }
}

enum ComposerKey { case up, down, enter, tab, escape, backspaceOnEmpty }

/// `NSTextView` in a scroll view, growing with its content.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String
    /// Returns true when the key was handled (layered keys live in ComposerView).
    var onKey: (ComposerKey) -> Bool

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
        textView.onKey = onKey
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

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        if tv.string != text { tv.string = text; context.coordinator.measure() }
        tv.onKey = onKey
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
            tv.enclosingScrollView?.hasVerticalScroller = h > 180
        }
    }
}

final class SubmittingTextView: NSTextView {
    var onKey: ((ComposerKey) -> Bool)?
    var placeholder = ""

    override func keyDown(with event: NSEvent) {
        guard !hasMarkedText() else { return super.keyDown(with: event) }  // input methods first
        let mods = event.modifierFlags.intersection([.shift, .option, .command, .control])
        let key: ComposerKey? = switch event.keyCode {
        case 36 where mods.isEmpty: .enter
        case 76 where mods.isEmpty: .enter
        case 48 where mods.isEmpty: .tab
        case 53: .escape
        case 126 where mods.isEmpty: .up
        case 125 where mods.isEmpty: .down
        case 51 where string.isEmpty: .backspaceOnEmpty
        default: nil
        }
        if let key, onKey?(key) == true { return }
        // Unhandled Tab/arrows keep their text-view meaning; Return without a handler inserts a newline.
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
