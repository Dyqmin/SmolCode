import SwiftUI

/// A side panel maximized over the Session (ADR 0195). The row keeps every width as it was, so the Session's text never
/// wraps again: the panel is laid out once over both places and moves there. `SlidingPanel` runs it.
@MainActor @Observable
public final class PanelCover {
    /// What was asked for.
    public private(set) var wanted = false
    /// The panel is laid out over the Session: from the start of growing to the end of shrinking.
    public internal(set) var covering = false
    /// Nothing of the Session shows: it's out of the way, where its AppKit views get no clicks, keys or cursors.
    public internal(set) var settled = false
    /// How far the panel still is from covering the Session.
    public let slide = PanelSlides()
    /// The Session panel's width: how much wider the covering panel is. Not observed.
    @ObservationIgnored var beside: CGFloat = 0

    init() {}

    public func toggle() { wanted.toggle() }
    public func end() { if wanted { wanted = false } }

    /// The panel is gone: the next time it opens at its own width.
    func reset() {
        end()
        if covering { covering = false }
        if settled { settled = false }
        slide.end(0)
    }
}

/// How a `PanelRow` places a child that's part of a cover.
enum PanelCovering: Equatable {
    /// Over the Session's panel and its own place.
    case covers
    /// Out of sight, at its own size; or at `width`, while panels slide: nobody sees it, so its text wraps after the slide.
    case covered(width: CGFloat?)

    var hides: Bool { if case .covered = self { true } else { false } }
}

struct PanelCoveringKey: LayoutValueKey {
    static let defaultValue: PanelCovering? = nil
}
