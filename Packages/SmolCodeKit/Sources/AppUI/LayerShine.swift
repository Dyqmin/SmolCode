import AppKit
import SwiftUI

/// A soft band of `color` that sweeps left to right across the view, then rests, on a loop (ADR 0155): masked by a
/// running step's title, it reads as a slow shine over the text. Run by Core Animation like `LayerDots` (ADR 0146),
/// so the app does no work per frame.
struct LayerShine: NSViewRepresentable {
    var color: Color
    /// One sweep, and the whole cycle including the rest after it.
    var sweep: Double = 1.6
    var period: Double = 2.8

    func makeNSView(context: Context) -> LayerShineView { LayerShineView() }

    func updateNSView(_ view: LayerShineView, context: Context) {
        view.update(color: NSColor(color), sweep: sweep, period: period)
    }
}

final class LayerShineView: NSView {
    private let gradient = CAGradientLayer()
    private var color: NSColor = .clear
    private var sweep = 1.6, period = 2.8

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Layer-hosting: the view draws nothing itself, its layer holds the band.
        let root = CALayer()
        layer = root
        wantsLayer = true
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        root.addSublayer(gradient)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Clicks and hovers go to the row under the shine.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(color: NSColor, sweep: Double, period: Double) {
        let restart = sweep != self.sweep || period != self.period
        self.color = color
        self.sweep = sweep
        self.period = period
        paint()
        if restart || gradient.animation(forKey: "shine") == nil { animate() }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        animate()  // a layer can lose its animations while its view is out of a window
    }

    /// The colour, resolved in the view's appearance (a dynamic colour has no single `cgColor`).
    private func paint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            gradient.colors = [color.withAlphaComponent(0).cgColor, color.cgColor, color.withAlphaComponent(0).cgColor]
        }
        CATransaction.commit()
    }

    private func animate() {
        gradient.removeAnimation(forKey: "shine")
        // Off the left edge at rest, so the text shows plain between sweeps.
        gradient.locations = [-0.4, -0.2, 0]
        guard window != nil else { return }
        let move = CABasicAnimation(keyPath: "locations")
        move.fromValue = [-0.4, -0.2, 0]
        move.toValue = [1, 1.2, 1.4]
        move.duration = sweep
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        let cycle = CAAnimationGroup()
        cycle.animations = [move]
        cycle.duration = period
        cycle.repeatCount = .infinity
        cycle.isRemovedOnCompletion = false
        // Cycles start at whole periods of the shared clock, so running titles shine together.
        let now = CACurrentMediaTime()
        cycle.beginTime = gradient.convertTime(now - now.truncatingRemainder(dividingBy: period), from: nil)
        gradient.add(cycle, forKey: "shine")
    }
}
