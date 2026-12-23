import AppKit
import SwiftUI

/// WCAG 2.1 contrast over "#RRGGBB" colors, for the places where a color has to be fitted to what it sits on
/// (ADR 0184): status colors on the selected row, tinted text on its own wash.
public enum Contrast {
    typealias RGB = (r: Double, g: Double, b: Double)

    /// The contrast ratio of two colors; alpha is ignored (`over` first).
    public static func ratio(_ a: String, _ b: String) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// `color` ("#RRGGBBAA" or with its alpha times `opacity`) flattened over an opaque background.
    public static func over(_ color: String, _ background: String, opacity: Double = 1) -> String {
        mix(background, color, alpha(color) * opacity)
    }

    /// `color` moved toward `end` only as far as it must to reach `minimum` on every background, keeping its hue.
    public static func fitted(_ color: String, on backgrounds: [String], toward end: String, minimum: Double) -> String {
        for step in 0...20 {
            let c = mix(color, end, Double(step) / 20)
            if backgrounds.allSatisfy({ ratio(c, $0) >= minimum }) { return c }
        }
        return end
    }

    static func mix(_ a: String, _ b: String, _ t: Double) -> String {
        let x = rgb(a), y = rgb(b)
        func channel(_ p: Double, _ q: Double) -> Int { Int((p + (q - p) * t).rounded()) }
        return String(format: "#%02X%02X%02X", channel(x.r, y.r), channel(x.g, y.g), channel(x.b, y.b))
    }

    static func luminance(_ hex: String) -> Double {
        func linear(_ v: Double) -> Double {
            let c = v / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let c = rgb(hex)
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    private static func rgb(_ hex: String) -> RGB {
        let v = UInt32(hex.drop { $0 == "#" }.prefix(6), radix: 16) ?? 0
        return (Double((v >> 16) & 0xFF), Double((v >> 8) & 0xFF), Double(v & 0xFF))
    }

    private static func alpha(_ hex: String) -> Double {
        let digits = hex.drop { $0 == "#" }
        guard digits.count == 8, let a = UInt32(digits.suffix(2), radix: 16) else { return 1 }
        return Double(a) / 255
    }
}

extension Palette {
    /// The selected sidebar row's fill as it looks: `selection` may carry alpha.
    var selectionFill: String { Contrast.over(selection, sidebar) }

    /// Quiet text and marks on the selected row (the time, the cache ring).
    public static let mutedOnSelection = 0.7

    /// A status color fitted to the selected row, whose fill can be the opposite tone of the sidebar: 3:1, the
    /// minimum for marks.
    func fittedOnSelection(_ color: KeyPath<Palette, String>) -> String {
        Contrast.fitted(self[keyPath: color], on: [selectionFill], toward: Contrast.over(onSelection, selectionFill), minimum: 3)
    }

    /// Text in a status color on a wash of that color, over the content or a raised panel: 4.5:1.
    func fittedOnOwnWash(_ color: KeyPath<Palette, String>, opacity: Double, dark: Bool) -> String {
        let tint = self[keyPath: color]
        let washes = [content, raised].map { Contrast.over(tint, $0, opacity: opacity) }
        // On dark, a step toward white first: tinted text reads softer than the full color (ADR 0103).
        return Contrast.fitted(dark ? Contrast.mix(tint, "#FFFFFF", 0.3) : tint, on: washes, toward: text, minimum: 4.5)
    }
}

extension Palette {
    /// The terminal's 16 ANSI colors (ADR 0197), black to white, then their bright forms: the theme's own hues, each
    /// fitted to 4.5:1 on the content. Black and white keep their roles as backgrounds: on dark, black is the window's
    /// shade; on light, black is the text and white a gray that still shows (3:1).
    public func ansi(dark: Bool) -> [String] {
        let hues = [removed, added, needsYou, link, merged, "#56B6C2"].map {
            Contrast.fitted($0, on: [content], toward: text, minimum: 4.5)
        }
        let bright = hues.map { Contrast.mix($0, heading, 0.3) }
        return dark ? [window] + hues + [body, textTertiary] + bright + [heading]
            : [text] + hues + [textQuaternary, textTertiary] + bright + [textSecondary]
    }
}

extension Theme {
    /// A status color for the selected sidebar row.
    public func colorOnSelection(_ color: KeyPath<Palette, String>) -> Color {
        guard surface == .ink else { return palette.color(color) }
        return Color(nsColor: NSColor(hex: palette.fittedOnSelection(color)))
    }

    /// Text in a status color inside a pill washed with the same color.
    public func textOnOwnWash(_ color: KeyPath<Palette, String>, opacity: Double) -> Color {
        guard surface == .ink else { return palette.color(color) }
        return Color(nsColor: NSColor(hex: palette.fittedOnOwnWash(color, opacity: opacity, dark: isDarkInk)))
    }
}
