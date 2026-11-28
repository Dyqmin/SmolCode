import AppCore
import AppKit
import CoreGraphics
import SwiftUI

/// The one spring used for all motion, in physical terms. Derived into both SwiftUI and Core Animation
/// so AppKit and SwiftUI parts settle identically (docs/product/principles.md).
public struct SpringToken: Sendable, Codable, Equatable {
    public var mass: CGFloat
    public var stiffness: CGFloat
    public var damping: CGFloat

    public init(mass: CGFloat = 1, stiffness: CGFloat, damping: CGFloat) {
        self.mass = mass
        self.stiffness = stiffness
        self.damping = damping
    }

    /// Damping ratio ζ = c / (2√(km)). 1 is critically damped (no overshoot); the default 0.8 overshoots slightly.
    public var dampingRatio: CGFloat { damping / (2 * (stiffness * mass).squareRoot()) }
}

/// Spacing scale in points.
public struct Spacing: Sendable, Codable, Equatable {
    public var xs: CGFloat = 4
    public var s: CGFloat = 8
    public var m: CGFloat = 12
    public var l: CGFloat = 20
    public var xl: CGFloat = 32
    public init() {}
}

/// Corner radii (always drawn continuous). Nested shapes are concentric: inner = outer − padding
/// (docs/product/visual-design.md).
public struct Radius: Sendable, Codable, Equatable {
    /// Inline code, tool rows, small buttons.
    public var small: CGFloat = 6
    /// Code blocks, wash cards.
    public var medium: CGFloat = 10
    /// Prompt bubbles.
    public var bubble: CGFloat = 14
    /// Floating glass: composer, Catch-up card, Picker.
    public var large: CGFloat = 18
    public init() {}
}

/// The app's own colors (visual-design.md, "Color"; ADR 0065), as hex strings so a Layout or mod can
/// override them. The accent is used in both surface styles; the shades and text levels in `ink` only.
public struct Palette: Sendable, Codable, Equatable {
    /// Warm amber: the selected Session, Send, links, focus, the one primary action.
    public var accent = "#E9A23B"
    /// The accent in light mode (system style): darker, so links stay readable on white.
    public var accentLight = "#B86E00"
    /// Ink: the main area (transcript, top bar).
    public var window = "#141416"
    /// Ink: the sidebar, a step above the window.
    public var sidebar = "#1A1A1D"
    /// Ink: filled panels beside the transcript (Session cards).
    public var panel = "#202024"
    /// Ink: raised panels over the transcript (alerts, Picker), the lightest shade.
    public var raised = "#2A2A2F"
    /// Ink: body text, about 85% white.
    public var body = "#D8D8DC"
    /// Ink: headings, brighter than body.
    public var heading = "#F4F4F6"
    /// Attention: working, a slow gray pulse (ADR 0067).
    public var working = "#8E8E93"
    /// Attention: needs you, a faster yellow pulse, clearly apart from the amber accent.
    public var needsYou = "#FFD23F"
    /// Attention: done, not reviewed yet.
    public var done = "#4CC38A"
    /// Links in replies (ink): a calm blue, not the accent, like the desktop app.
    public var link = "#7AA8EE"

    public init() {}

    /// Lenient: colors added later fall back to their defaults.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Palette()
        func v(_ k: CodingKeys, _ f: String) throws -> String { try c.decodeIfPresent(String.self, forKey: k) ?? f }
        accent = try v(.accent, d.accent); accentLight = try v(.accentLight, d.accentLight)
        window = try v(.window, d.window); sidebar = try v(.sidebar, d.sidebar)
        panel = try v(.panel, d.panel); raised = try v(.raised, d.raised)
        body = try v(.body, d.body); heading = try v(.heading, d.heading)
        working = try v(.working, d.working); needsYou = try v(.needsYou, d.needsYou)
        done = try v(.done, d.done); link = try v(.link, d.link)
    }

    /// The accent, darker in light appearance.
    public var accentColor: Color {
        let dark = NSColor(hex: accent), light = NSColor(hex: accentLight)
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .aqua ? light : dark })
    }

    public func color(_ hex: KeyPath<Palette, String>) -> Color { Color(nsColor: NSColor(hex: self[keyPath: hex])) }
}

extension NSColor {
    /// "#RRGGBB" (or "#RRGGBBAA"); anything unreadable is magenta, so a typo in a Layout file shows.
    public convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else {
            self.init(srgbRed: 1, green: 0, blue: 1, alpha: 1); return
        }
        let rgba = s.count == 6 ? (v << 8) | 0xFF : v
        self.init(srgbRed: CGFloat((rgba >> 24) & 0xFF) / 255, green: CGFloat((rgba >> 16) & 0xFF) / 255,
                  blue: CGFloat((rgba >> 8) & 0xFF) / 255, alpha: CGFloat(rgba & 0xFF) / 255)
    }
}

/// Semantic colors: the app's palette for the accent and Attention, system colors for the rest.
public enum ThemeColor: String, Sendable, Codable, CaseIterable {
    case accent, primaryText, secondaryText, separator, error, success
    case needsYou, working, doneUnreviewed, idle

    public var color: Color {
        let p = Palette()
        switch self {
        case .accent: return p.accentColor
        case .primaryText: return .primary
        case .secondaryText: return .secondary
        case .separator: return Color(nsColor: .separatorColor)
        case .error: return Color(nsColor: .systemRed)
        case .success: return Color(nsColor: .systemGreen)
        case .needsYou: return p.color(\.needsYou)
        case .working: return p.color(\.working)
        case .doneUnreviewed: return p.color(\.done)
        case .idle: return Color(nsColor: .tertiaryLabelColor)
        }
    }

    public static func attention(_ state: AttentionState) -> ThemeColor {
        switch state {
        case .needsYou: .needsYou
        case .working: .working
        case .doneUnreviewed: .doneUnreviewed
        case .idle: .idle
        }
    }
}

/// How the window and floating chrome are drawn (visual-design.md, "Surfaces"; ADR 0065).
public enum SurfaceStyle: String, Sendable, Codable, CaseIterable {
    /// System window backgrounds and clear Liquid Glass; light and dark follow the system.
    case system
    /// Always dark: the window and sidebar are close dark shades from `Palette`, cards are filled panels, floating
    /// chrome is ink glass with an edge (ADR 0065).
    case ink
}

/// Theme tokens shared by every Layout (and later, mods).
public struct Theme: Sendable, Codable, Equatable {
    public var spring: SpringToken
    public var spacing: Spacing
    public var radius: Radius
    /// The transcript's readable column: content is at most this wide, centered.
    public var readableWidth: CGFloat
    public var surface: SurfaceStyle
    public var type: Typography
    public var palette: Palette

    public init(spring: SpringToken, spacing: Spacing = Spacing(), radius: Radius = Radius(), readableWidth: CGFloat = 680,
                surface: SurfaceStyle = .ink, type: Typography = Typography(), palette: Palette = Palette()) {
        self.spring = spring
        self.spacing = spacing
        self.radius = radius
        self.readableWidth = readableWidth
        self.surface = surface
        self.type = type
        self.palette = palette
    }

    /// Lenient: tokens added later fall back to their defaults.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Theme.default
        spring = try c.decodeIfPresent(SpringToken.self, forKey: .spring) ?? d.spring
        spacing = try c.decodeIfPresent(Spacing.self, forKey: .spacing) ?? d.spacing
        radius = try c.decodeIfPresent(Radius.self, forKey: .radius) ?? d.radius
        readableWidth = try c.decodeIfPresent(CGFloat.self, forKey: .readableWidth) ?? d.readableWidth
        surface = try c.decodeIfPresent(SurfaceStyle.self, forKey: .surface) ?? d.surface
        type = try c.decodeIfPresent(Typography.self, forKey: .type) ?? d.type
        palette = try c.decodeIfPresent(Palette.self, forKey: .palette) ?? d.palette
    }

    /// Slightly underdamped (ζ = 0.8, ADR 0044): a small overshoot, settled in about 0.45 s.
    public static let `default` = Theme(spring: SpringToken(mass: 1, stiffness: 320, damping: 0.8 * 2 * 320.0.squareRoot()))
}

/// Reading sizes for the transcript (visual-design.md, "Typography"; ADR 0040). Tuned against the desktop app:
/// prose a step above the macOS body size, with room between lines and blocks.
public struct Typography: Sendable, Codable, Equatable {
    /// Agent prose and prompts.
    public var prose: CGFloat = 15
    /// Extra space between wrapped lines of prose (≈1.5 line height at 15 pt).
    public var proseLineSpacing: CGFloat = 6
    /// Space between blocks of a reply (paragraphs, lists, code).
    public var blockSpacing: CGFloat = 14
    /// Step group lines and expanded steps: secondary, one step below prose.
    public var secondary: CGFloat = 14
    /// Code blocks, commands, paths.
    public var code: CGFloat = 13
    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Typography()
        prose = try c.decodeIfPresent(CGFloat.self, forKey: .prose) ?? d.prose
        proseLineSpacing = try c.decodeIfPresent(CGFloat.self, forKey: .proseLineSpacing) ?? d.proseLineSpacing
        blockSpacing = try c.decodeIfPresent(CGFloat.self, forKey: .blockSpacing) ?? d.blockSpacing
        secondary = try c.decodeIfPresent(CGFloat.self, forKey: .secondary) ?? d.secondary
        code = try c.decodeIfPresent(CGFloat.self, forKey: .code) ?? d.code
    }
}

/// How much of a component is covered by floating siblings of an `overlay` node, plus the window's own top
/// safe area (the toolbar). A scrolling component that runs under them insets its content by these.
public struct FloatingInsets: Sendable, Equatable {
    public var top: CGFloat = 0
    public var bottom: CGFloat = 0
    /// The toolbar's height above the component.
    public var safeTop: CGFloat = 0
    /// The overlay's width (the `trailing` child hides when it doesn't fit beside the readable column).
    public var width: CGFloat = 0
    public init(top: CGFloat = 0, bottom: CGFloat = 0, safeTop: CGFloat = 0) {
        self.top = top
        self.bottom = bottom
        self.safeTop = safeTop
    }
}

extension EnvironmentValues {
    @Entry public var theme: Theme = .default
    @Entry public var floatingInsets = FloatingInsets()
}
