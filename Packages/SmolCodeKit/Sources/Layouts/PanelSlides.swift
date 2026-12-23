import SwiftUI

/// The panels sliding in or out beside the Session now (ADRs 0191, 0201). A slide starts by laying the row out as it will
/// be at the end: with an opening panel in, with a closing one out. From there the finished pieces only move, from where they
/// were to where they are laid out, so nothing changes width at the end. A panel moves its own width; the Session's trailing
/// controls move with it, and its readable column as far as its leading edge does.
/// What a slide lays out (`distance`, `laidOut`, `overhang`) any view may read. The moving value (`shift`) is observed apart from
/// it and read only by the modifiers below (`SlidesWithPanels`, `ColumnSlides`), so a slide's start doesn't redraw the Layout.
@MainActor @Observable
public final class PanelSlides {
    private struct Slide {
        var width: CGFloat
        /// The row is laid out without it: it's closing.
        var laidOut: Bool
    }
    /// By the panel's place in the row, leading first.
    private var moving: [Int: Slide] = [:]
    /// How far in each of them is, 0 to 1. On its own: views that read only `moving` aren't updated when it changes.
    private var progress: [Int: CGFloat] = [:]

    public init() {}

    /// How far the sliding panels travel together. Doesn't change during a slide.
    public var distance: CGFloat { moving.values.reduce(0) { $0 + $1.width } }

    /// The part of `distance` that belongs to closing panels: the row is laid out with them gone.
    public func laidOut(from place: Int = 0) -> CGFloat {
        moving.reduce(0) { $0 + ($1.key >= place && $1.value.laidOut ? $1.value.width : 0) }
    }

    /// How much of their place opening panels haven't covered yet at the most: what's beside them draws that far past its edge.
    public var overhang: CGFloat { distance - laidOut() }

    /// How far out the panel at `place` still is, with those after it; from 0, what the Session's panel has left to
    /// give. Changed in `withAnimation`, it's the effects' animatable value.
    public func shift(from place: Int = 0) -> CGFloat {
        moving.reduce(0) { $0 + ($1.key >= place ? $1.value.width * (1 - (progress[$1.key] ?? 1)) : 0) }
    }

    /// Starts a slide where the panel is: all the way out or in, or wherever a slide it turns around has it.
    public func begin(_ place: Int, width: CGFloat, open: Bool) {
        if moving[place] == nil {
            progress[place] = open ? 0 : 1
            moving[place] = Slide(width: width, laidOut: !open)
        } else if moving[place]?.laidOut != !open {
            moving[place]?.laidOut = !open
        }
    }

    public func move(_ place: Int, to progress: CGFloat) {
        guard moving[place] != nil else { return }
        self.progress[place] = progress
    }

    /// The panel's real width, when the row gave it less than it asked for.
    public func measured(_ place: Int, width: CGFloat) {
        guard let slide = moving[place], slide.width != width else { return }
        moving[place]?.width = width
    }

    public func end(_ place: Int) {
        guard moving[place] != nil else { return }
        moving[place] = nil
        progress[place] = nil
    }
}

/// Moves its content with sliding panels (`PanelShift`). It reads the moving value itself, so the view that uses it isn't
/// updated when a slide starts to move.
public struct SlidesWithPanels: ViewModifier {
    let slides: PanelSlides?
    var place = 0
    /// Laid out as with the panels in, also while they close (a maximized panel).
    var laidOutIn = false
    let travel: CGFloat

    public init(_ slides: PanelSlides?, from place: Int = 0, laidOutIn: Bool = false, travel: CGFloat) {
        self.slides = slides
        self.place = place
        self.laidOutIn = laidOutIn
        self.travel = travel
    }

    public func body(content: Content) -> some View {
        content.modifier(PanelShift(shift: slides?.shift(from: place) ?? 0, distance: slides?.distance ?? 0,
                                    laidOut: laidOutIn ? 0 : slides?.laidOut(from: place) ?? 0, travel: travel))
    }
}

/// `ColumnShift`, reading the moving value itself, as `SlidesWithPanels` does.
struct ColumnSlides: ViewModifier {
    let slides: PanelSlides
    var edge: HorizontalEdge = .trailing
    let leading: @Sendable (CGFloat) -> CGFloat

    func body(content: Content) -> some View {
        content.modifier(ColumnShift(shift: slides.shift(), distance: slides.distance, laidOut: slides.laidOut(), edge: edge, leading: leading))
    }
}

/// Moves a finished view sideways as far as a slide still has to go, never past either end (the spring overshoots).
public struct PanelShift: GeometryEffect {
    var shift: CGFloat
    let distance: CGFloat
    /// The part of `distance` whose panels are laid out gone (`PanelSlides.laidOut`). Not animated: it changes with the layout.
    let laidOut: CGFloat
    /// From where this view is with the panels in to where it is with them out; negative towards the leading edge.
    let travel: CGFloat

    public init(shift: CGFloat, distance: CGFloat, laidOut: CGFloat = 0, travel: CGFloat) {
        self.shift = shift
        self.distance = distance
        self.laidOut = laidOut
        self.travel = travel
    }

    @MainActor public init(_ slides: PanelSlides, from place: Int = 0, travel: CGFloat) {
        self.init(shift: slides.shift(from: place), distance: slides.distance, laidOut: slides.laidOut(from: place), travel: travel)
    }

    public var animatableData: CGFloat {
        get { shift }
        set { shift = newValue }
    }

    public func effectValue(size: CGSize) -> ProjectionTransform {
        guard distance > 0 else { return ProjectionTransform() }
        return ProjectionTransform(CGAffineTransform(translationX: travel * (min(max(shift / distance, 0), 1) - laidOut / distance), y: 0))
    }
}

/// Moves what holds a readable column so that the column's leading edge goes from its place in the narrow Session panel to
/// its place in the wide one, or back, the environment card's room included. The leading edge, since the column's own width may
/// differ between the two: lines start where they did, and a wider one's end comes out from under the panel.
struct ColumnShift: GeometryEffect {
    var shift: CGFloat
    let distance: CGFloat
    /// As in `PanelShift`.
    var laidOut: CGFloat = 0
    /// The side the panel slides on. At the leading edge the wide Session panel also starts further out.
    var edge: HorizontalEdge = .trailing
    /// Where the column starts in a panel this wide.
    let leading: @Sendable (CGFloat) -> CGFloat

    var animatableData: CGFloat {
        get { shift }
        set { shift = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard distance > 0 else { return ProjectionTransform() }
        let narrow = size.width - laidOut
        let travel = leading(narrow + distance) - leading(narrow) - (edge == .leading ? distance : 0)
        return ProjectionTransform(CGAffineTransform(translationX: travel * (min(max(shift / distance, 0), 1) - laidOut / distance), y: 0))
    }
}

/// The Session's panel reaches this much further while panels slide: what they haven't covered yet.
public struct Overhang: Shape {
    let leading: CGFloat, trailing: CGFloat

    public init(leading: CGFloat, trailing: CGFloat) {
        self.leading = leading
        self.trailing = trailing
    }

    public func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - leading, y: rect.minY, width: rect.width + leading + trailing, height: rect.height))
    }
}
