import CoreGraphics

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
}

/// Theme tokens shared by every Layout (and later, mods).
public struct Theme: Sendable, Codable, Equatable {
    public var spring: SpringToken

    public init(spring: SpringToken) {
        self.spring = spring
    }

    // Placeholder values. Tuning is Milestone 1 work.
    public static let `default` = Theme(spring: SpringToken(stiffness: 300, damping: 30))
}
