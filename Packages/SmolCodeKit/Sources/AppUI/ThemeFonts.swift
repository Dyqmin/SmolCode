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
