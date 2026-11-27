import QuartzCore
import SwiftUI

public extension SpringToken {
    /// SwiftUI animation for this spring, or `nil` when Reduce Motion is on (one switch for the app).
    func animation(reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return .interpolatingSpring(mass: mass, stiffness: stiffness, damping: damping)
    }

    /// Core Animation spring with the same physics, or `nil` when Reduce Motion is on.
    func caAnimation(keyPath: String, reduceMotion: Bool) -> CASpringAnimation? {
        guard !reduceMotion else { return nil }
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = mass
        animation.stiffness = stiffness
        animation.damping = damping
        animation.duration = animation.settlingDuration
        return animation
    }
}
