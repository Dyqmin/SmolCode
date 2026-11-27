import AppCore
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

/// Semantic colors. Everything falls back to system colors and the user's accent color.
public enum ThemeColor: String, Sendable, Codable, CaseIterable {
    case accent, primaryText, secondaryText, separator, error, success
    case needsYou, working, doneUnreviewed, idle

    public var color: Color {
        switch self {
        case .accent: .accentColor
        case .primaryText: .primary
        case .secondaryText: .secondary
        case .separator: Color(nsColor: .separatorColor)
        case .error: Color(nsColor: .systemRed)
        case .success: Color(nsColor: .systemGreen)
        case .needsYou: Color(nsColor: .systemOrange)
        case .working: .accentColor
        case .doneUnreviewed: Color(nsColor: .systemGreen)
        case .idle: Color(nsColor: .tertiaryLabelColor)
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

/// How the window and floating chrome are drawn (visual-design.md, "Surfaces"; ADR 0035).
public enum SurfaceStyle: String, Sendable, Codable, CaseIterable {
    /// System window backgrounds and clear Liquid Glass; light and dark follow the system.
    case system
    /// Always dark: the window is an ink slab over a blur of the desktop, floating chrome is ink glass with a
    /// hairline edge.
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

    public init(spring: SpringToken, spacing: Spacing = Spacing(), radius: Radius = Radius(), readableWidth: CGFloat = 680,
                surface: SurfaceStyle = .ink, type: Typography = Typography()) {
        self.spring = spring
        self.spacing = spacing
        self.radius = radius
        self.readableWidth = readableWidth
        self.surface = surface
        self.type = type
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
