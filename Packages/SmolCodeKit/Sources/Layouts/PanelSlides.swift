import SwiftUI

/// The panels sliding in or out beside the Session now (ADR 0191). While one slides, the row is laid out as if it were
/// all the way in, so nothing changes width: the finished pieces only move. A panel starts its own width further out;
/// the Session's trailing controls move with it and its readable column half as far, as the centers of both widths are.
/// Read only by the small effects below, so a slide doesn't redraw the Layout.
@MainActor @Observable
public final class PanelSlides {
    private struct Slide {
        var width: CGFloat
        var progress: CGFloat
    }
    /// By the panel's place in the row, leading first.
    private var moving: [Int: Slide] = [:]

    public init() {}

    /// How far the sliding panels travel together. Doesn't change during a slide.
    public var distance: CGFloat { moving.values.reduce(0) { $0 + $1.width } }

    /// How far out the panel at `place` still is, with those after it; from 0, what the Session's panel has left to
    /// give. Changed in `withAnimation`, it's the effects' animatable value.
    public func shift(from place: Int = 0) -> CGFloat {
        moving.reduce(0) { $0 + ($1.key >= place ? $1.value.width * (1 - $1.value.progress) : 0) }
    }

    /// Starts a slide where the panel is: all the way out or in, or wherever a slide it turns around has it.
    public func begin(_ place: Int, width: CGFloat, open: Bool) {
        if moving[place] == nil { moving[place] = Slide(width: width, progress: open ? 0 : 1) }
    }

    public func move(_ place: Int, to progress: CGFloat) { moving[place]?.progress = progress }

    /// The panel's real width, when the row gave it less than it asked for.
    public func measured(_ place: Int, width: CGFloat) {
        guard let slide = moving[place], slide.width != width else { return }
        moving[place]?.width = width
    }

    public func end(_ place: Int) { moving[place] = nil }
}

/// Moves a finished view sideways as far as a slide still has to go, never past either end (the spring overshoots).
public struct PanelShift: GeometryEffect {
    var shift: CGFloat
    let distance: CGFloat
    /// How far this view moves over the whole slide; negative towards the leading edge.
    let travel: CGFloat

    public init(shift: CGFloat, distance: CGFloat, travel: CGFloat) {
        self.shift = shift
        self.distance = distance
        self.travel = travel
    }

    public var animatableData: CGFloat {
        get { shift }
        set { shift = newValue }
    }

    public func effectValue(size: CGSize) -> ProjectionTransform {
        guard distance > 0 else { return ProjectionTransform() }
        return ProjectionTransform(CGAffineTransform(translationX: travel * min(max(shift / distance, 0), 1), y: 0))
    }
}

/// Moves what holds a readable column so that the column goes from its place in the wide Session panel to its place in
/// the narrow one, the environment card's room included.
struct ColumnShift: GeometryEffect {
    var shift: CGFloat
    let distance: CGFloat
    /// The side the panel slides on. At the leading edge the wide Session panel also starts further out.
    var edge: HorizontalEdge = .trailing
    /// The card's room at a panel width.
    let shiftAtWidth: @Sendable (CGFloat) -> CGFloat

    var animatableData: CGFloat {
        get { shift }
        set { shift = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard distance > 0 else { return ProjectionTransform() }
        let wide = size.width + distance
        let travel = ((wide - shiftAtWidth(wide)) - (size.width - shiftAtWidth(size.width))) / 2
            - (edge == .leading ? distance : 0)
        return ProjectionTransform(CGAffineTransform(translationX: travel * min(max(shift / distance, 0), 1), y: 0))
    }
}

/// The Session's panel reaches this much further while panels slide: what they haven't covered yet.
struct Overhang: Shape {
    let leading: CGFloat, trailing: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - leading, y: rect.minY, width: rect.width + leading + trailing, height: rect.height))
    }
}
