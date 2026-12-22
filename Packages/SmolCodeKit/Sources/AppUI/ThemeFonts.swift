import AppKit
import Layouts
import SwiftUI

/// Fonts from the theme's font tokens (ADR 0089). Chrome uses `ui`/`uiMono`; transcript text uses `reply`/
/// `replyMono`. The sizes of the text styles are the macOS ones, so `.ui(.caption)` sits where `.caption` did.
extension Font {
    enum UIStyle {
        case title, title2, title3, headline, body, callout, subheadline, footnote, caption, caption2

        var size: CGFloat {
            switch self {
            case .title: 22
            case .title2: 17
            case .title3: 15
            case .headline, .body: 13
            case .callout: 12
            case .subheadline: 11
            case .footnote, .caption, .caption2: 10
            }
        }

        var weight: Font.Weight { self == .headline ? .semibold : .regular }
    }

    /// Chrome text in the theme's chrome family.
    @MainActor static func ui(_ style: UIStyle) -> Font { ui(size: style.size, weight: style.weight) }
    @MainActor static func ui(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        FontFamily.font(Theme.current.fonts.chrome, size: size, weight: weight)
    }

    /// Monospaced chrome text (paths, branches, key caps, diff lines).
    @MainActor static func uiMono(_ style: UIStyle) -> Font { uiMono(size: style.size, weight: style.weight) }
    @MainActor static func uiMono(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        FontFamily.font(Theme.current.fonts.chromeMono, size: size, weight: weight)
    }

    /// Transcript text (replies, prompts) in the theme's reply family.
    @MainActor static func reply(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        FontFamily.font(Theme.current.fonts.reply, size: size, weight: weight)
    }

    /// Code in the transcript.
    @MainActor static func replyMono(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        FontFamily.font(Theme.current.fonts.replyMono, size: size, weight: weight)
    }
}

extension NSFont {
    @MainActor static func ui(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        FontFamily.nsFont(Theme.current.fonts.chrome, size: size, weight: weight)
    }
    @MainActor static func uiMono(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        FontFamily.nsFont(Theme.current.fonts.chromeMono, size: size, weight: weight)
    }
    @MainActor static func reply(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        FontFamily.nsFont(Theme.current.fonts.reply, size: size, weight: weight)
    }
    @MainActor static func replyMono(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        FontFamily.nsFont(Theme.current.fonts.replyMono, size: size, weight: weight)
    }
}

// MARK: Text colors (ADR 0099)

extension View {
    /// The theme's text levels for `.primary`, `.secondary` and `.tertiary` (ink only; the system style keeps the
    /// system's label colors). Applied at the window's root and again at the root of popovers, sheets and the
    /// sidebar's List, which don't reliably pass the foreground style down.
    func themedText(_ theme: Theme) -> some View {
        modifier(ThemedText(theme: theme))
    }
}

extension View {
    /// The root of a popover or sheet (ADR 0099): the theme's text levels on the theme's raised color (ink), so it
    /// reads like the design's opaque popovers instead of the system's glass.
    func themedPresentation(_ theme: Theme) -> some View {
        themedText(theme)
            .presentationBackground(theme.surface == .ink ? AnyShapeStyle(theme.palette.color(\.raised)) : AnyShapeStyle(.regularMaterial))
    }
}

extension View {
    /// The code theme (ADR 0125) for the Files panel and Find in Files: its colors, text levels, accent and tone
    /// (ADR 0126) in place of the app theme's. Nothing changes while both inherit.
    func codeThemed() -> some View { modifier(CodeThemed()) }
}

private struct CodeThemed: ViewModifier {
    @Environment(\.codeTheme) private var codeTheme

    func body(content: Content) -> some View {
        if let codeTheme {
            content.environment(\.theme, codeTheme).themedText(codeTheme).tint(codeTheme.palette.accentColor)
                .environment(\.colorScheme, codeTheme.colorScheme)  // its own tone (ADR 0126)
        } else {
            content
        }
    }
}

private struct ThemedText: ViewModifier {
    let theme: Theme

    func body(content: Content) -> some View {
        if theme.surface == .ink {
            content.foregroundStyle(theme.palette.color(\.text), theme.palette.color(\.textSecondary),
                                    theme.palette.color(\.textTertiary))
        } else {
            content
        }
    }
}

/// A theme text level as a style, for `foregroundStyle`: `.textSecondary` instead of SwiftUI's `.secondary` (ADR 0184).
/// Applied straight to a `Text`, `.secondary` and `.tertiary` ignore the levels `themedText` sets and fade the first one
/// to 50% and 25%, which fell to 1.7:1; this one always resolves to the theme's own color.
struct TextLevelStyle: ShapeStyle {
    let level: ThemeText.Level
    func resolve(in environment: EnvironmentValues) -> Color { environment.theme.textColor(level) }
}

extension ShapeStyle where Self == TextLevelStyle {
    static var textPrimary: TextLevelStyle { .init(level: .primary) }
    static var textSecondary: TextLevelStyle { .init(level: .secondary) }
    static var textTertiary: TextLevelStyle { .init(level: .tertiary) }
    static var textQuaternary: TextLevelStyle { .init(level: .quaternary) }
}

extension Theme {
    /// A text level as a fixed color (ink: the palette's; system: the label colors). For places that restyle
    /// relative levels themselves, like the sidebar List's section headers.
    func textColor(_ level: ThemeText.Level) -> Color {
        guard surface == .ink else {
            switch level {
            case .primary: return .primary
            case .secondary: return .secondary
            case .tertiary: return Color(nsColor: .tertiaryLabelColor)
            case .quaternary: return Color(nsColor: .quaternaryLabelColor)
            }
        }
        switch level {
        case .primary: return palette.color(\.text)
        case .secondary: return palette.color(\.textSecondary)
        case .tertiary: return palette.color(\.textTertiary)
        case .quaternary: return palette.color(\.textQuaternary)
        }
    }
}

/// Text colors for AppKit views (the composer's text view, the diff table, the Plan view): the theme's in ink,
/// the system's label colors otherwise.
enum ThemeText {
    enum Level: Sendable { case primary, secondary, tertiary, quaternary }

    @MainActor static func color(_ level: Level, in theme: Theme = Theme.current) -> NSColor {
        guard theme.surface == .ink else {
            switch level {
            case .primary: return .labelColor
            case .secondary: return .secondaryLabelColor
            case .tertiary: return .tertiaryLabelColor
            case .quaternary: return .quaternaryLabelColor
            }
        }
        let p = theme.palette
        switch level {
        case .primary: return NSColor(hex: p.text)
        case .secondary: return NSColor(hex: p.textSecondary)
        case .tertiary: return NSColor(hex: p.textTertiary)
        case .quaternary: return NSColor(hex: p.textQuaternary)
        }
    }
}
