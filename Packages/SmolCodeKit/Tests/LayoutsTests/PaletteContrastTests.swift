import Foundation
import Testing
@testable import Layouts

/// Text contrast (ADR 0168): every bundled ink palette, dark and light, meets WCAG 2.1 AA on every surface text
/// sits on. Text levels need 4.5:1 (small text); `textQuaternary` (separators, disabled) needs 3:1, the
/// non-text minimum.
@MainActor
struct PaletteContrastTests {
    static let surfaces: [(String, KeyPath<Palette, String>)] = [
        ("window", \.window), ("sidebar", \.sidebar), ("content", \.content),
        ("panel", \.panel), ("raised", \.raised), ("field", \.field),
    ]
    static let levels: [(String, KeyPath<Palette, String>, Double)] = [
        ("body", \.body, 4.5), ("heading", \.heading, 4.5), ("text", \.text, 4.5),
        ("textSecondary", \.textSecondary, 4.5), ("textTertiary", \.textTertiary, 4.5),
        ("textQuaternary", \.textQuaternary, 3),
    ]

    @Test func bundledPalettesMeetAA() {
        for preset in ThemeStore.bundled() where preset.theme.surface == .ink {
            for tone in [InkTone.dark, .light] {
                let p = preset.theme.resolved(tone: tone).palette
                for (level, text, minimum) in Self.levels {
                    for (surface, background) in Self.surfaces {
                        let ratio = Self.contrast(p[keyPath: text], p[keyPath: background])
                        #expect(ratio >= minimum,
                                "\(preset.id) \(tone): \(level) on \(surface) is \(String(format: "%.2f", ratio)):1")
                    }
                }
            }
        }
    }

    /// WCAG 2.1 contrast ratio of two opaque "#RRGGBB" colors.
    static func contrast(_ a: String, _ b: String) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func luminance(_ hex: String) -> Double {
        let v = UInt32(hex.dropFirst().prefix(6), radix: 16) ?? 0
        func channel(_ shift: UInt32) -> Double {
            let c = Double((v >> shift) & 0xFF) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }
}
