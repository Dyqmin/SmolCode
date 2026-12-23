import AppKit
import SwiftUI

/// Dots drawn by Core Animation layers, with a looping opacity animation the render server runs: the app does no
/// work per frame. A SwiftUI `TimelineView` drove these before, which made SwiftUI update and AppKit lay the
/// window out on every frame: one pulsing Attention dot kept a debug build at 11–20% CPU while the app sat idle.
/// Every animation's cycle is set against the same clock (`CACurrentMediaTime`), so dots in the same state pulse
/// together, wherever they are.
struct LayerDots: NSViewRepresentable {
    /// Each dot's frame within a box of `box`, which is centred in the view.
    var dots: [CGRect]
    var box: CGSize
    var color: Color
    /// Nil keeps the dots still, fully opaque (Reduce Motion).
    var animation: LoopingOpacity?

    func makeNSView(context: Context) -> LayerDotsView { LayerDotsView() }

    func updateNSView(_ view: LayerDotsView, context: Context) {
        view.update(dots: dots, box: box, color: NSColor(color), animation: animation)
    }
}

/// A looping opacity: `wave` goes down to `low` and back, eased, once per `period`; `fade` lights up at once and
/// fades to `low` over the period. Each dot's cycle starts `stagger` later than the one before.
struct LoopingOpacity: Equatable {
    enum Curve { case wave, fade }
    var period: Double
    var low: Double
    var stagger: Double = 0
    var curve: Curve
}

final class LayerDotsView: NSView {
    private var dots: [CGRect] = []
    private var box: CGSize = .zero
    private var color: NSColor = .clear
    private var animation: LoopingOpacity?
    private var layers: [CALayer] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Layer-hosting: the view draws nothing itself, its layer holds the dots.
        let root = CALayer()
        root.isGeometryFlipped = true
        layer = root
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    nonisolated override var isFlipped: Bool { true }

    /// Clicks and hovers go to what's under the dots (a row, a button).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(dots: [CGRect], box: CGSize, color: NSColor, animation: LoopingOpacity?) {
        let reshaped = dots != self.dots || box != self.box
        let restart = reshaped || animation != self.animation
        self.dots = dots
        self.box = box
        self.color = color
        self.animation = animation
        if layers.count != dots.count {
            layers.forEach { $0.removeFromSuperlayer() }
            layers = dots.map { _ in CALayer() }
            layers.forEach { layer?.addSublayer($0) }
        }
        if reshaped { place() }
        paint()
        if restart { animate() }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        place()
    }

    /// The dots' box centred in the view.
    private func place() {
        let origin = CGPoint(x: (bounds.width - box.width) / 2, y: (bounds.height - box.height) / 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (layer, frame) in zip(layers, dots) {
            layer.frame = frame.offsetBy(dx: origin.x, dy: origin.y)
            layer.cornerRadius = min(frame.width, frame.height) / 2
        }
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
            for layer in layers { layer.backgroundColor = color.cgColor }
        }
        CATransaction.commit()
    }

    private func animate() {
        for layer in layers {
            layer.removeAnimation(forKey: "pulse")
            layer.opacity = 1
        }
        guard let animation, window != nil else { return }
        let now = CACurrentMediaTime()
        for (i, layer) in layers.enumerated() {
            let pulse: CAAnimation
            switch animation.curve {
            case .wave:
                let wave = CABasicAnimation(keyPath: "opacity")
                wave.fromValue = 1
                wave.toValue = animation.low
                wave.duration = animation.period / 2
                wave.autoreverses = true
                wave.timingFunction = CAMediaTimingFunction(controlPoints: 0.37, 0, 0.63, 1)  // sine in-out: a cosine wave
                pulse = wave
            case .fade:
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [1, animation.low]
                fade.keyTimes = [0, 1]
                fade.duration = animation.period
                pulse = fade
            }
            pulse.repeatCount = .infinity
            // Cycles start at whole periods of the shared clock (plus this dot's stagger), so dots stay in step.
            let offset = (now - Double(i) * animation.stagger).truncatingRemainder(dividingBy: animation.period)
            pulse.beginTime = layer.convertTime(now - (offset < 0 ? offset + animation.period : offset), from: nil)
            pulse.isRemovedOnCompletion = false
            layer.add(pulse, forKey: "pulse")
        }
    }
}
