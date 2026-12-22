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
                .foregroundStyle(hovering ? .textPrimary : .textSecondary)
                .frame(width: theme.controls.icon, height: theme.controls.icon)
                .background(RoundedRectangle(cornerRadius: theme.radius.small, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? Wash.hover : 0)))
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
            .buttonStyle(.plain).foregroundStyle(.textSecondary).font(.ui(.caption))
            .help(help).accessibilityLabel(accessibilityLabel)
    }
}

/// A quote waiting to go with the next message (ADR 0110), above the composer or the side chat field: the reply
/// arrow, the quoted text on one line, and × to drop it.
struct QuoteChip: View {
    let text: String
    /// Code attached as context (ADR 0117): its file and lines, shown before the text; a click shows them.
    var place: String? = nil
    var show: (() -> Void)? = nil
    let onRemove: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.spacing.s) {
            Image(systemName: place == nil ? "arrowshape.turn.up.left" : "text.quote").foregroundStyle(.textSecondary)
            if let place {
                Text(place).font(.uiMono(size: theme.type.uiSmall)).foregroundStyle(.textSecondary).lineLimit(1).fixedSize()
            }
            Text("“\(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " "))”")
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            RemoveButton(help: "Don't send this quote", accessibilityLabel: "Remove quote", action: onRemove)
        }
        .contentShape(Rectangle())
        .onTapGesture { show?() }
        .font(.ui(.callout))
        .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.s)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: theme.radius.control, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quote: \(text)")
    }
}

/// Every usage bar in the app (context under the field, the context meter, plan usage): one height, a faint
/// track, a fill colored by `UsageLevel`, and optional marks (compactions, the plan window's pace) drawn as thin
/// lines the bar's own height. Width: fixed, or the space it's given.
struct UsageBar: View {
    let fraction: Double
    var marks: [Double] = []
    var width: CGFloat? = nil
    @Environment(\.theme) private var theme

    /// The one bar height (ADR 0103): consistent everywhere.
    static let height: CGFloat = 5

    var body: some View {
        let level = UsageLevel(fraction)
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule(style: .continuous).fill(Color.primary.opacity(0.1))
                Capsule(style: .continuous)
                    .fill(level == .neutral ? AnyShapeStyle(Color.primary.opacity(0.7)) : AnyShapeStyle(level.fill))
                    .frame(width: fraction > 0 ? max(Self.height, w * min(fraction, 1)) : 0)
                ForEach(marks.indices, id: \.self) { i in
                    Rectangle().fill(Color.primary.opacity(0.55))
                        .frame(width: 1.5, height: Self.height)
                        .offset(x: w * max(0, min(marks[i], 1)) - 0.75)
                }
            }
        }
        .frame(width: width, height: Self.height)
    }
}

extension View {
    /// The hairline at this panel's leading edge, below the bars, and its resize handle (side chat, Files panel): `spacing.panelGrab`
    /// wide, centered on the hairline, so it reaches into the panels on both sides. Dragging left widens the panel
    /// within `range`.
    func panelResizeEdge(width: Binding<Double>, range: ClosedRange<Double>) -> some View {
        modifier(PanelResizeEdge(width: width, range: range))
    }
}

private struct PanelResizeEdge: ViewModifier {
    @Binding var width: Double
    let range: ClosedRange<Double>
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            Hairline(axis: .vertical).padding(.top, TitleBar.height).allowsHitTesting(false)
        }
        .overlay(alignment: .leading) {
            PanelResizeHandle(width: $width, range: range, grab: theme.spacing.panelGrab)
                .offset(x: -theme.spacing.panelGrab / 2)
        }
    }
}

/// A panel's scroll view: its scroll bar shows for a moment when the pointer enters, then while scrolling.
class PanelScrollView: NSScrollView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        flashScrollers()
    }
}

/// A panel resize handle being dragged. To AppKit that isn't a live resize (`inLiveResize` stays false), so views
/// that measure by width (the transcript) check `isActive` too and finish their work on `didEnd`, as they do on
/// `NSWindow.didEndLiveResizeNotification` (ADR 0157).
@MainActor enum PanelDrag {
    static var isActive: Bool { dragging || slides > 0 }
    static let didEnd = Notification.Name("PanelDragDidEnd")
    static fileprivate(set) var dragging = false { didSet { ended(from: oldValue || slides > 0) } }
    /// Panels sliding in or out now (`SlidingPanel`): a changing width, like a drag.
    static fileprivate(set) var slides = 0 { didSet { ended(from: dragging || oldValue > 0) } }

    private static func ended(from wasActive: Bool) {
        if wasActive, !isActive { NotificationCenter.default.post(name: didEnd, object: nil) }
    }
}

/// A panel beside the Session (Files, side chat) that slides in from the trailing edge and out again on the spring
/// (ADR 0191), at its final width throughout. It's open from the start when it first appears that way (launch, another
/// Session): no slide.
struct SlidingPanel<Content: View>: View {
    /// Its place among the panels beside the Session, leading first.
    let place: Int
    let open: Bool
    let width: ClosedRange<CGFloat>
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme
    @Environment(MotionSettings.self) private var motion
    @Environment(ToggleState.self) private var toggles
    /// Still drawn while it slides out.
    @State private var shown: Bool
    /// Counts slides, so the end of one that was turned around does nothing.
    @State private var slide = 0
    @State private var sliding = false

    init(place: Int, open: Bool, width: ClosedRange<CGFloat>, @ViewBuilder content: () -> Content) {
        self.place = place
        self.open = open
        self.width = width
        self.content = content()
        _shown = State(initialValue: open)
    }

    var body: some View {
        if open || shown {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { toggles.slides.measured(place, width: $0) }
                .modifier(PanelShift(shift: toggles.slides.shift(from: place), distance: toggles.slides.distance))
                .allowsHitTesting(open)
                .onChange(of: open, initial: true) { if open != shown || sliding { move() } }
                .onDisappear { finish() }
                .panelWidth(width)
        }
    }

    private func move() {
        slide += 1
        let this = slide, open = open, slides = toggles.slides
        shown = true
        guard let spring = theme.spring.animation(reduceMotion: motion.reduceMotion) else {
            finish()
            shown = open
            return
        }
        slides.begin(place, width: width.upperBound, open: open)
        if !sliding { sliding = true; PanelDrag.slides += 1 }
        // After the pass that adds the panel, whose cost would eat the first frames.
        DispatchQueue.main.async {
            guard this == slide else { return }
            withAnimation(spring) { slides.move(place, to: open ? 1 : 0) }
            // Done where the spring first arrives: the effects stop at the edge, so its overshoot shows nothing.
            DispatchQueue.main.asyncAfter(deadline: .now() + theme.spring.arrival) {
                guard this == slide else { return }
                var still = Transaction(animation: nil)
                still.disablesAnimations = true
                withTransaction(still) {
                    shown = open
                    finish()
                }
            }
        }
    }

    private func finish() {
        toggles.slides.end(place)
        guard sliding else { return }
        sliding = false
        PanelDrag.slides -= 1
    }
}

/// A resize handle `grab` wide (a panel's leading gap; the Files panel's tree divider, `spacing.s` by default):
/// dragging left widens the panel, within `range`, and the width is the caller's (usually remembered in `@AppStorage`).
struct PanelResizeHandle: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    var grab: CGFloat?
    @Environment(\.theme) private var theme
    @State private var dragStart: Double?
    /// Resets when the drag ends or is cancelled, so `PanelDrag` always ends.
    @GestureState private var dragging = false

    var body: some View {
        Color.clear.frame(width: grab ?? theme.spacing.s)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { g in
                    PanelDrag.dragging = true
                    let start = dragStart ?? width
                    dragStart = start
                    width = min(max(start - g.translation.width, range.lowerBound), range.upperBound)
                }
                .onEnded { _ in dragStart = nil })
            .onChange(of: dragging) { _, now in
                guard !now else { return }
                dragStart = nil
                PanelDrag.dragging = false
            }
            .accessibilityHidden(true)
    }
}

/// The bar across the top of a search dialog (Session search, Find in Files): the magnifier, the field and what
/// follows it. One height for both, a field's height plus a little room (ADR 0119).
struct SearchDialogBar<Field: View, Trailing: View>: View {
    @ViewBuilder var field: Field
    @ViewBuilder var trailing: Trailing
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.spacing.m) {
            Image(systemName: "magnifyingglass").foregroundStyle(.textTertiary)
            field
            trailing
        }
        .padding(.leading, theme.spacing.ml).padding(.trailing, theme.spacing.s)
        .frame(height: theme.controls.bar + theme.spacing.m)
    }
}
