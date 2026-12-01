import Layouts
import SwiftUI

// Shared components (visual-design.md, "Components"; ADR 0075). A control that appears in more than one place
// lives here and is reused, never rebuilt: sizes and spacing come from `Theme`, so every copy looks and behaves
// the same.

/// A text field with a round send button: every place you write to Claude outside the composer (side chats,
/// diff comments, plan comments, Revise). Return sends, Shift- or Option-Return starts a new line, Escape
/// cancels (when `onCancel` is set). One line sits centered beside the button; more lines grow upward. The
/// text is cleared after sending. While `busy`, the button stops the reply instead (when `onStop` is set).
/// No surface of its own: put it in a card, a popover, or `messageFieldSurface()`.
struct MessageField: View {
    let placeholder: String
    var font: Font = .callout
    var lineLimit: ClosedRange<Int> = 1...8
    /// The send button's tooltip and accessibility label.
    var sendHelp = "Send (Return)"
    var sendLabel = "Send"
    /// Sending with no text (Revise with comments only).
    var allowsEmpty = false
    /// False keeps the button disabled (nothing to send to yet).
    var enabled = true
    var busy = false
    var onStop: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil
    var focusOnAppear = true
    /// The field takes focus again whenever this changes (another side chat opened).
    var focusKey: AnyHashable? = nil
    let onSubmit: (String) -> Void

    @Environment(\.theme) private var theme
    @State private var text = ""
    @FocusState private var focused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { enabled && !busy && (allowsEmpty || !trimmed.isEmpty) }

    var body: some View {
        HStack(alignment: .bottom, spacing: theme.spacing.s) {
            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.plain).font(font).lineLimit(lineLimit)
                .focused($focused)
                // As tall as the send button, so one line sits centered beside it.
                .frame(minHeight: theme.controls.send)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) || press.modifiers.contains(.option) { text += "\n" } else { submit() }
                    return .handled
                }
                .onExitCommand(perform: onCancel)
            if busy, let onStop {
                Button(action: onStop) { Image(systemName: "stop.fill") }
                    .buttonStyle(.washCircleProminent)
                    .help("Stop the reply").accessibilityLabel("Stop")
            } else {
                Button(action: submit) { Image(systemName: "arrow.up") }
                    .buttonStyle(.washCircleProminent)
                    .disabled(!canSend)
                    .help(sendHelp).accessibilityLabel(sendLabel)
            }
        }
        // After the view is in the window: focusing in onAppear is too early, and the composer keeps the keys.
        .task { if focusOnAppear { await focusSoon() } }
        .onChange(of: focusKey) { Task { await focusSoon() } }
    }

    private func focusSoon() async {
        try? await Task.sleep(for: .milliseconds(120))
        focused = true
    }

    private func submit() {
        guard canSend else { return }
        let t = trimmed
        text = ""
        onSubmit(t)
    }
}

extension View {
    /// The surface a free-standing `MessageField` sits in (the side chat's field, Revise): the composer's field
    /// surface at `radius.large` (ADR 0100).
    func messageFieldSurface(_ theme: Theme) -> some View {
        padding(theme.spacing.s).padding(.leading, theme.spacing.s)
            .fieldSurface(theme, radius: theme.radius.large)
    }
}

/// A small icon-only button: secondary, a faint wash on hover (action bars, panel headers, removing a comment).
/// `accessibilityLabel` nil hides it from VoiceOver (when the row offers the same thing as a named action).
struct IconButton: View {
    let systemImage: String
    let help: String
    var accessibilityLabel: String? = nil
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.ui(size: theme.type.uiSmall))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: theme.controls.icon, height: theme.controls.icon)
                .background(RoundedRectangle(cornerRadius: theme.radius.small, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.07 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovering = $0 }
        .accessibilityHidden(accessibilityLabel == nil)
        .accessibilityLabel(accessibilityLabel ?? help)
    }
}

/// The small × that removes something from a chip or a comment card (an attached `!` output, a diff comment):
/// caption-sized, secondary, no wash.
struct RemoveButton: View {
    let help: String
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "xmark") }
            .buttonStyle(.plain).foregroundStyle(.secondary).font(.ui(.caption))
            .help(help).accessibilityLabel(accessibilityLabel)
    }
}
