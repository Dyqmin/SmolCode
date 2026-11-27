import AppKit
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

/// The app's one Reduce Motion switch, observed from the system setting. Tests can override it.
@MainActor @Observable
public final class MotionSettings {
    public var reduceMotion: Bool
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    public init(reduceMotion: Bool? = nil) {
        self.reduceMotion = reduceMotion ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard reduceMotion == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            }
        }
    }

    /// Runs `body` with the spring, or instantly under Reduce Motion.
    public func animate(_ theme: Theme = .default, _ body: () -> Void) {
        if let animation = theme.spring.animation(reduceMotion: reduceMotion) {
            withAnimation(animation, body)
        } else {
            body()
        }
    }
}
