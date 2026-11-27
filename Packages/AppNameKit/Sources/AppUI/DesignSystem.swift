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

    /// Floating chrome (composer, Picker, Catch-up card, banners): Liquid Glass in the Theme's surface style.
    /// `ink` is glass tinted near-black with a hairline edge lit from above.
    func floatingGlass(_ theme: Theme) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius.large, style: .continuous)
        return modifier(FloatingGlass(surface: theme.surface, shape: shape))
    }

    /// The same glass in another shape (the status panel's top-rounded slab at the window's bottom edge).
    func floatingGlass<S: InsettableShape>(_ theme: Theme, in shape: S) -> some View {
        modifier(FloatingGlass(surface: theme.surface, shape: shape))
    }

    /// Centers content in the transcript's readable column (at most `readableWidth`, 24 pt side margins).
    func readableColumn(_ theme: Theme = .default) -> some View {
        frame(maxWidth: theme.readableWidth, alignment: .leading)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
            .environment(\.theme, theme)  // rows hosted in the table don't inherit the window's environment
    }
}

private struct FloatingGlass<S: InsettableShape>: ViewModifier {
    let surface: SurfaceStyle
    let shape: S

    func body(content: Content) -> some View {
        switch surface {
        case .system:
            content.glassEffect(.regular, in: shape)
        case .ink:
            content
                .overlay {
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.04)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .glassEffect(.regular.tint(.black.opacity(0.75)), in: shape)
        }
    }
}

/// The window's own surface. `ink`: always dark, a slab over a blur of the desktop, pure black at the top and
/// fading to 40% black at the bottom (visual-design.md, "Surfaces").
struct WindowSurface: ViewModifier {
    let surface: SurfaceStyle

    func body(content: Content) -> some View {
        switch surface {
        case .system:
            content
        case .ink:
            content
                .preferredColorScheme(.dark)
                .containerBackground(for: .window) {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        // Pure black through the top third, then letting more of the desktop through towards the bottom.
                        Rectangle().fill(LinearGradient(stops: [.init(color: .black, location: 0),
                                                               .init(color: .black, location: 0.35),
                                                               .init(color: .black.opacity(0.4), location: 1)],
                                                        startPoint: .top, endPoint: .bottom))
                    }
                    .ignoresSafeArea()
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
    var tint: Color = .accentColor

    func makeBody(configuration: Configuration) -> some View {
        WashButtonBody(configuration: configuration, prominent: prominent, shape: shape, tint: tint)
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
    let tint: Color
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let outline = shape == .circle ? AnyShape(Circle()) : AnyShape(Capsule(style: .continuous))
        configuration.label
            .font(shape == .circle ? .system(size: 11, weight: .bold) : .callout.weight(.medium))
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, shape == .circle ? 0 : 12)
            .padding(.vertical, shape == .circle ? 0 : 5)
            .frame(width: shape == .circle ? 26 : nil, height: shape == .circle ? 26 : nil)
            .background {
                outline.fill(prominent ? AnyShapeStyle(tint.opacity(hovering ? 0.85 : 1))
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
}
