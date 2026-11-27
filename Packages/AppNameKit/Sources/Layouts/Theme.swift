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

    /// Damping ratio ζ = c / (2√(km)). 1 is critically damped: no overshoot ("motion responds, never performs").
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

/// Theme tokens shared by every Layout (and later, mods).
public struct Theme: Sendable, Codable, Equatable {
    public var spring: SpringToken
    public var spacing: Spacing

    public init(spring: SpringToken, spacing: Spacing = Spacing()) {
        self.spring = spring
        self.spacing = spacing
    }

    /// Critically damped (ζ = 1): settles in ~0.35 s without overshoot.
    public static let `default` = Theme(spring: SpringToken(mass: 1, stiffness: 320, damping: 2 * 320.0.squareRoot()))
}

extension EnvironmentValues {
    @Entry public var theme: Theme = .default
}
