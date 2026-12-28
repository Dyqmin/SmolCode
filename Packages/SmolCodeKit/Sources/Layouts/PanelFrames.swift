import CoreGraphics

/// Where the window's panes go (ADR 0202): the sidebar, the Session, then the side panels, from left to right. A pure function
/// of the window's width and what's open, so `PanelShell` only has to place them.
struct PanelFrames: Equatable {
    /// A pane's place along the window.
    struct Span: Equatable {
        var x: CGFloat
        var width: CGFloat
        var end: CGFloat { x + width }
    }

    /// A panel beside the Session.
    struct Side: Equatable {
        var open: Bool
        /// The width it asks for.
        var width: CGFloat
        /// The width it needs to be of use, which it gets before panels share what's left.
        var usable: CGFloat = 0
        /// It lies over the Session's place too (`PanelCover`).
        var covers = false
    }

    var sidebar: Span?
    var session: Span
    var sides: [Span]

    /// The Session keeps at least this (ADR 0112).
    static let minSession: CGFloat = ContentPanelMetrics.minWidth

    /// `sidebar`: nil without one. A closed panel is just past its edge, at the width it would have.
    ///
    /// Panels are whole points wide, so every pane starts on a pixel. A dragged edge left the sidebar at a fraction, and in a
    /// scroll view between two pixels AppKit's autoscroll (which runs all the while text is being selected) moves the
    /// content by that fraction again and again: the transcript crept left and jumped back a point.
    init(width total: CGFloat, sidebar: Side?, sides: [Side]) {
        func whole(_ side: Side) -> Side {
            var side = side
            side.width.round()
            return side
        }
        let sidebar = sidebar.map(whole), sides = sides.map(whole)
        var start: CGFloat = 0
        if let sidebar {
            let width = min(sidebar.width, max(0, total - Self.minSession).rounded(.down))
            self.sidebar = Span(x: sidebar.open ? 0 : -width, width: width)
            if sidebar.open { start = width }
        }
        let widths = Self.share(max(0, total - start - Self.minSession), among: sides).map { $0.rounded(.down) }
        let session = max(total - start - widths.reduce(0, +), 0)
        self.session = Span(x: start, width: session)
        var x = start + session
        self.sides = zip(sides, widths).map { side, width in
            guard side.open else { return Span(x: total, width: min(side.width, max(0, total - start - Self.minSession))) }
            defer { x += width }
            return side.covers ? Span(x: start, width: x + width - start) : Span(x: x, width: width)
        }
    }

    /// What each open panel gets of `room`. Two sharing too little would both be useless: what makes one usable goes to the
    /// trailing one first, then they share evenly, each up to what it asks for.
    static func share(_ room: CGFloat, among sides: [Side]) -> [CGFloat] {
        var widths = sides.map { _ in CGFloat(0) }, left = room
        for i in sides.indices.reversed() where sides[i].open {
            let need = min(sides[i].usable, sides[i].width)
            guard need <= left else { continue }
            widths[i] = need
            left -= need
        }
        var group = sides.indices.filter { sides[$0].open && widths[$0] < sides[$0].width }
        while left > 0.5, !group.isEmpty {
            let part = left / CGFloat(group.count)
            for i in group {
                let add = min(part, sides[i].width - widths[i])
                widths[i] += add
                left -= add
            }
            group.removeAll { sides[$0].width - widths[$0] <= 0.5 }
        }
        return widths
    }
}
