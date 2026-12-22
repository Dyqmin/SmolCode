import Layouts
import SwiftUI

// The shared pieces of docs/product/visual-design.md: the wash surface and the one flat button family.

extension View {
    /// A flat wash surface for things inside content (prompts, code, tool results, cards). With a `tint`
    /// (an Attention color or red for errors) it gets a faint fill and a 1 pt stroke.
    func wash(radius: CGFloat, tint: Color? = nil, opacity: Double = 0.06) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background {
            if let tint {
                shape.fill(tint.opacity(0.08)).overlay(shape.strokeBorder(tint.opacity(0.35), lineWidth: 1))
            } else {
                shape.fill(Color.primary.opacity(opacity))
            }
        }
    }

    /// Floating chrome (composer, Picker, banners): Liquid Glass in the Theme's surface style.
    /// `ink` is glass tinted near-black with a hairline edge lit from above.
    func floatingGlass(_ theme: Theme) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius.large, style: .continuous)
        return modifier(FloatingGlass(theme: theme, shape: shape))
    }

    /// A text field you write in (the composer, the side chat's field; ADR 0100). Ink: an opaque `palette.field`
    /// fill with a 1 pt `fieldEdge`, like the design. System: the floating glass.
    func fieldSurface(_ theme: Theme, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return Group {
            if theme.surface == .ink {
                background(shape.fill(theme.palette.color(\.field)))
                    .overlay(shape.strokeBorder(theme.palette.color(\.fieldEdge), lineWidth: 1).allowsHitTesting(false))
            } else {
                floatingGlass(theme, in: shape)
            }
        }
    }

    /// Chrome that floats *over* content and must read at a glance (alerts, the command Picker, prompt
    /// history). In `ink` it's an opaque raised panel, a step lighter than the window, with a visible edge and
    /// a soft shadow: translucent glass over the transcript blurred the text behind into its own. `system`
    /// keeps the native glass. `shadow: false` when a window of its own draws it (a hover card, ADR 0179).
    func raisedPanel(_ theme: Theme, shadow: Bool = true) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius.large, style: .continuous)
        return modifier(RaisedPanel(theme: theme, shape: shape, shadow: shadow))
    }

    /// A filled panel beside content (Session cards). In `ink` it's a flat fill a shade above the window, no
    /// edge: depth from close shades instead of outlines (ADR 0065). `system` keeps the floating glass.
    func filledPanel(_ theme: Theme) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius.large, style: .continuous)
        return modifier(FilledPanel(theme: theme, shape: shape))
    }

    /// The same glass in another shape (the status panel's top-rounded slab at the window's bottom edge).
    func floatingGlass<S: InsettableShape>(_ theme: Theme, in shape: S) -> some View {
        modifier(FloatingGlass(theme: theme, shape: shape))
    }

    /// Centers content in the transcript's readable column (at most `readableWidth`, 24 pt side margins), left
    /// of an `aside` card's room (ADR 0103). Rows hosted in the table pass `trailing` themselves: they don't
    /// inherit the window's environment.
    func readableColumn(_ theme: Theme = .default, trailing: CGFloat? = nil) -> some View {
        modifier(ReadableColumn(theme: theme, trailing: trailing))
    }
}

private struct FilledPanel<S: InsettableShape>: ViewModifier {
    let theme: Theme
    let shape: S

    func body(content: Content) -> some View {
        switch theme.surface {
        case .system: content.glassEffect(.regular, in: shape)
        case .ink: content.background(shape.fill(theme.palette.color(\.panel)))
        }
    }
}

private struct RaisedPanel<S: InsettableShape>: ViewModifier {
    let theme: Theme
    let shape: S
    let shadow: Bool

    func body(content: Content) -> some View {
        switch theme.surface {
        case .system:
            content.glassEffect(.regular, in: shape)
        case .ink:
            content
                .background(shape.fill(theme.palette.color(\.raised)))
                .overlay(shape.strokeBorder(Ink.raisedEdge(theme), lineWidth: 1).allowsHitTesting(false))
                .shadow(color: .black.opacity(shadow ? (theme.isDarkInk ? 0.55 : 0.14) : 0), radius: 18, y: 8)
        }
    }
}

/// The wash over something with no fill of its own (rows, ghost buttons, pills), in `primary` (ADR 0188). What has a
/// resting fill (cards, wash buttons) deepens its own instead.
enum Wash {
    static let hover = 0.07
    /// Selected, or its popover is open.
    static let on = 0.1
    static let pressed = 0.14
}

/// Marks the current choice in a menu or Picker, at the row's end; the row keeps its icon (ADR 0188).
struct ChosenMark: View {
    @Environment(\.theme) private var theme
    var body: some View {
        Image(systemName: "checkmark").font(.ui(size: theme.type.uiSmall, weight: .semibold)).foregroundStyle(.primary)
    }
}

/// Ink surface colors (visual-design.md). The shades themselves are in `Theme.palette`.
enum Ink {
    /// A raised panel's 1 pt edge: light on dark ink, dark on light ink.
    static func raisedEdge(_ theme: Theme) -> Color { theme.isDarkInk ? .white.opacity(0.10) : .black.opacity(0.08) }

    /// Floating glass's edge, lit from above: top and bottom colors.
    static func glassEdge(_ theme: Theme) -> [Color] {
        theme.isDarkInk ? [.white.opacity(0.18), .white.opacity(0.08)] : [.black.opacity(0.06), .black.opacity(0.12)]
    }
}

/// A dismiss ×: a small round button that is visible on any surface.
struct DismissButton: View {
    @Environment(\.theme) private var theme
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.ui(size: theme.type.uiCaption, weight: .bold))
                .foregroundStyle(.primary.opacity(hover ? 0.95 : 0.7))
                .frame(width: theme.controls.icon, height: theme.controls.icon)
                .background(Circle().fill(Color.primary.opacity(hover ? 0.16 : 0.09)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Dismiss")
        .accessibilityLabel("Dismiss")
    }
}

private struct FloatingGlass<S: InsettableShape>: ViewModifier {
    let theme: Theme
    let shape: S

    func body(content: Content) -> some View {
        // Ink: the glass is tinted with the window's shade (ADR 0098), so a warm palette stays warm.
        let tint = theme.palette.color(\.window)
        switch theme.surface {
        case .system:
            content.glassEffect(.regular, in: shape)
        case .ink:
            content
                .overlay {
                    shape.strokeBorder(LinearGradient(colors: Ink.glassEdge(theme), startPoint: .top, endPoint: .bottom),
                                       lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .glassEffect(.regular.tint(tint.opacity(0.8)), in: shape)
        }
    }
}

/// The window's own surface (visual-design.md, "Surfaces"). Both styles take the app's accent as their tint
/// (selection, links, focus, toggles). `ink`: an opaque shade (`palette.window`, ADR 0065) in the theme's tone,
/// dark or light (ADR 0102), with the palette's text levels.
struct WindowSurface: ViewModifier {
    let theme: Theme

    func body(content: Content) -> some View {
        switch theme.surface {
        case .system:
            content.tint(theme.palette.accentColor)
        case .ink:
            content
                .tint(theme.palette.accentColor)
                .themedText(theme)
                .preferredColorScheme(theme.inkTone == .light ? .light : .dark)
                .containerBackground(for: .window) {
                    Rectangle().fill(theme.palette.color(\.window)).ignoresSafeArea()
                }
        }
    }
}

/// The flat button family: a circle for a symbol, a pill for a label. Neutral wash by default; `prominent`
/// (accent fill) is for the single primary action. Pressed buttons give 3% on the spring.
struct WashButtonStyle: ButtonStyle {
    enum Shape { case pill, circle }
    var prominent = false
    var shape: Shape = .pill
    /// nil: the app's accent (the environment's tint).
    var tint: Color?
    /// A circle's diameter; nil is `controls.send`.
    var size: CGFloat?

    func makeBody(configuration: Configuration) -> some View {
        WashButtonBody(configuration: configuration, prominent: prominent, shape: shape, tint: tint, size: size)
    }
}

extension ButtonStyle where Self == WashButtonStyle {
    static var wash: WashButtonStyle { WashButtonStyle() }
    static var washProminent: WashButtonStyle { WashButtonStyle(prominent: true) }
    static var washCircle: WashButtonStyle { WashButtonStyle(shape: .circle) }
    static var washCircleProminent: WashButtonStyle { WashButtonStyle(prominent: true, shape: .circle) }
}

private struct WashButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    let shape: WashButtonStyle.Shape
    let tint: Color?
    let size: CGFloat?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let outline = shape == .circle ? AnyShape(Circle()) : AnyShape(Capsule(style: .continuous))
        configuration.label
            .font(shape == .circle ? .ui(size: theme.type.uiCaption, weight: .bold) : .ui(.callout).weight(.medium))
            .foregroundStyle(prominent ? AnyShapeStyle(theme.palette.onAccentColor) : AnyShapeStyle(.primary))
            .padding(.horizontal, shape == .circle ? 0 : theme.spacing.m)
            .padding(.vertical, shape == .circle ? 0 : theme.spacing.xs)
            .frame(width: shape == .circle ? size ?? theme.controls.send : nil, height: shape == .circle ? size ?? theme.controls.send : nil)
            .background {
                outline.fill(prominent ? (tint.map { AnyShapeStyle($0.opacity(hovering ? 0.85 : 1)) }
                                          ?? AnyShapeStyle(.tint.opacity(hovering ? 0.85 : 1)))
                                       : AnyShapeStyle(Color.primary.opacity(hovering ? 0.12 : 0.07)))
            }
            .contentShape(outline)
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .onHover { hovering = $0 }
            .animation(theme.spring.animation(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Short relative times for the sidebar: "now", "4m", "3h", "2d", then a date.
enum RelativeTime {
    static func short(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, now.timeIntervalSince(date))
        switch s {
        case ..<60: return "now"
        case ..<3600: return "\(Int(s / 60))m"
        case ..<86_400: return "\(Int(s / 3600))h"
        case ..<(7 * 86_400): return "\(Int(s / 86_400))d"
        default: return date.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    /// "5m ago", "3h ago", "2d ago"; "now" in the first minute and a date ("Dec 3") after a week.
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let short = short(date, now: now)
        let s = now.timeIntervalSince(date)
        return s < 60 || s >= 7 * 86_400 ? short : short + " ago"
    }

    /// When `short`'s label for `date` next changes after `now`; nil once it's a date.
    static func nextChange(after now: Date, for date: Date) -> Date? {
        let s = max(0, now.timeIntervalSince(date))
        let step: TimeInterval
        switch s {
        case ..<3600: step = 60
        case ..<86_400: step = 3600
        case ..<(7 * 86_400): step = 86_400
        default: return nil
        }
        return date.addingTimeInterval(((s / step).rounded(.down) + 1) * step)
    }

    /// A TimelineView schedule that wakes only when the label changes, so idle rows cost nothing. The sidebar's
    /// `lastActivityAt` is whole minutes, so the rows of the last hour all wake on the same minute. Like
    /// `CacheClock.Schedule`: each entry lands 1 ms after its boundary (the label already rounds to the new value),
    /// and it ends on `.distantFuture`, since SwiftUI (macOS 26) polls every frame, for good, for a finite
    /// schedule's last entry.
    struct Schedule: TimelineSchedule {
        let date: Date?

        func entries(from start: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
            var next: Date? = start
            return AnyIterator {
                guard let current = next else { return nil }
                if current == .distantFuture {
                    next = nil
                } else {
                    next = date.flatMap { RelativeTime.nextChange(after: current, for: $0) }?.addingTimeInterval(0.001)
                        ?? .distantFuture
                }
                return current
            }
        }
    }
}

/// A small plain icon with a hover wash (sidebar Section headers, composer chips' menus).
struct BarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { BarButtonBody(configuration: configuration) }

    private struct BarButtonBody: View {
        @Environment(\.theme) private var theme
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .labelStyle(.iconOnly)
                .font(.ui(size: theme.type.ui))
                .foregroundStyle(enabled ? .textSecondary : .textQuaternary)
                .frame(minWidth: theme.controls.icon + theme.spacing.s - 2, minHeight: theme.controls.icon + theme.spacing.xxs)
                .background(RoundedRectangle(cornerRadius: theme.radius.small, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? Wash.pressed : hovering && enabled ? Wash.hover : 0)))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

private struct ReadableColumn: ViewModifier {
    let theme: Theme
    let trailing: CGFloat?
    @Environment(\.asideReserve) private var asideReserve

    func body(content: Content) -> some View {
        Group {
            if let trailing {
                content
                    .frame(maxWidth: theme.readableWidth, alignment: .leading)
                    .padding(.horizontal, theme.spacing.xl)
                    .padding(.trailing, trailing)
                    .frame(maxWidth: .infinity)
            } else {
                // Clear of the aside card: the shift depends on the width, so it's worked out as the column is laid out.
                ReadableColumnLayout(theme: theme, reserve: asideReserve) { content }
            }
        }
        .environment(\.theme, theme)  // rows hosted in the table don't inherit the window's environment
    }
}

/// The readable column beside the aside card (ADR 0103): `readableWidth` at most, `xl` margins, centered in the width
/// it's given and moved left by `AsideRoom.columnShift` of that width, like trailing padding of the shift would. Done in
/// layout so a resize changes no state (the shift as state laid the window out twice on every frame).
private struct ReadableColumnLayout: Layout {
    let theme: Theme
    let reserve: CGFloat

    private func column(in width: CGFloat) -> (x: CGFloat, width: CGFloat) {
        let margin = theme.spacing.xl
        let shift = AsideRoom.columnShift(width: width, reserve: reserve, theme: theme)
        let column = max(0, min(theme.readableWidth, width - shift - 2 * margin))
        return ((width - column - 2 * margin - shift) / 2 + margin, column)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        guard let width = proposal.width else {
            let ideal = child.sizeThatFits(ProposedViewSize(width: nil, height: proposal.height))
            return CGSize(width: min(ideal.width, theme.readableWidth) + 2 * theme.spacing.xl, height: ideal.height)
        }
        let height = child.sizeThatFits(ProposedViewSize(width: column(in: width).width, height: proposal.height)).height
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let c = column(in: bounds.width)
        child.place(at: CGPoint(x: bounds.minX + c.x, y: bounds.minY), anchor: .topLeading,
                    proposal: ProposedViewSize(width: c.width, height: bounds.height))
    }
}

/// A quiet 1 pt separator, the faint edge the cards use, for dividing panes inside a surface. The system
/// `Divider` is too bright on ink.
struct Hairline: View {
    var axis: SwiftUI.Axis = .horizontal

    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.07))
            .frame(width: axis == .vertical ? 1 : nil, height: axis == .horizontal ? 1 : nil)
            .accessibilityHidden(true)
    }
}
