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
                        let ratio = Contrast.ratio(p[keyPath: text], p[keyPath: background])
                        #expect(ratio >= minimum,
                                "\(preset.id) \(tone): \(level) on \(surface) is \(String(format: "%.2f", ratio)):1")
                    }
                }
            }
        }
    }

    /// Marks (3:1) and colored text (4.5:1) where they're drawn (ADR 0184).
    @Test func statusColorsShowOnTheirSurfaces() {
        let marks: [(String, KeyPath<Palette, String>)] = [("working", \.working), ("needsYou", \.needsYou), ("done", \.done)]
        let texts: [(String, KeyPath<Palette, String>)] = [("added", \.added), ("removed", \.removed), ("merged", \.merged), ("link", \.link)]
        each { name, p, _ in
            for (label, color) in marks {
                for surface in [p.sidebar, p.content, p.raised] {
                    let ratio = Contrast.ratio(p[keyPath: color], surface)
                    #expect(ratio >= 3, "\(name): \(label) on \(surface) is \(ratio)")
                }
            }
            for (label, color) in texts {
                for surface in [p.content, p.raised] {
                    let ratio = Contrast.ratio(p[keyPath: color], surface)
                    #expect(ratio >= 4.5, "\(name): \(label) on \(surface) is \(ratio)")
                }
            }
        }
    }

    /// The selected row can be the opposite tone of the sidebar: its dots, ring, PR mark and quiet text are fitted to it.
    @Test func theSelectedRowKeepsItsStatusVisible() {
        each { name, p, _ in
            for color in [\Palette.working, \.needsYou, \.done, \.added, \.removed, \.merged] {
                let ratio = Contrast.ratio(p.fittedOnSelection(color), p.selectionFill)
                #expect(ratio >= 3, "\(name): \(p[keyPath: color]) on the selection is \(ratio)")
            }
            let muted = Contrast.over(p.onSelection, p.selectionFill, opacity: Palette.mutedOnSelection)
            #expect(Contrast.ratio(muted, p.selectionFill) >= 4.5, "\(name): quiet text on the selection")
        }
    }

    /// Mode and status pills: colored text on a wash of its own color, up to the hovered 20%.
    @Test func tintedPillsAreReadable() {
        each { name, p, dark in
            for color in [\Palette.needsYou, \.done, \.added, \.removed, \.link] {
                for opacity in [0.12, 0.13, 0.2] {
                    let text = p.fittedOnOwnWash(color, opacity: opacity, dark: dark)
                    for surface in [p.content, p.raised] {
                        let ratio = Contrast.ratio(text, Contrast.over(p[keyPath: color], surface, opacity: opacity))
                        #expect(ratio >= 4.5, "\(name): \(p[keyPath: color]) at \(opacity) is \(ratio)")
                    }
                }
            }
        }
    }

    /// The terminal's colors on its background (ADR 0197). Black on dark is a background, not text.
    @Test func terminalColorsAreReadable() {
        each { name, p, dark in
            let ansi = p.ansi(dark: dark)
            #expect(ansi.count == 16)
            for (i, color) in ansi.enumerated() where !(dark && i == 0) {
                let ratio = Contrast.ratio(color, p.content), minimum = !dark && i == 7 ? 3 : 4.5
                #expect(ratio >= minimum, "\(name): ANSI \(i) \(color) is \(ratio)")
            }
        }
    }

    @Test func fittingChangesNothingThatAlreadyPasses() {
        #expect(Contrast.fitted("#FBBF24", on: ["#1C1A17"], toward: "#FFFFFF", minimum: 3) == "#FBBF24")
        #expect(Contrast.over("#FFFFFF80", "#000000") == "#808080")
    }

    private func each(_ check: (String, Palette, Bool) -> Void) {
        for preset in ThemeStore.bundled() where preset.theme.surface == .ink {
            for tone in [InkTone.dark, .light] {
                check("\(preset.id) \(tone)", preset.theme.resolved(tone: tone).palette, tone == .dark)
            }
        }
    }
}
