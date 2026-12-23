import SwiftUI

/// The Layout's horizontal `stack` (ADR 0112): like an `HStack`, but minimums hold. Every child first gets its
/// minimum width; then children with a bounded maximum (panels beside the Session: Files up to its remembered
/// width, the side chat's fixed width) get the extra space up to that maximum; what's left goes to the unbounded
/// ones (the Session's panel). An `HStack` splits space between flexible children evenly and lets the row
/// overflow the window instead. A closing panel (`PanelLeaving`) takes no room: it's placed just past where it was, and
/// moves there. A child that draws nothing (a closed panel) gets no gap.
///
/// A child says its range with `panelWidth(_:)`; one that doesn't is measured at no width and at
/// unlimited width, which lays its whole content out twice more at sizes it never takes (and SwiftUI keeps those
/// layouts: ~5 MB with the Session's and the Files panel).
struct PanelRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = self.widths(for: proposal.width, subviews)
        let shown = widths.filter { $0 > 0 }
        let width = shown.reduce(0, +) + spacing * CGFloat(max(shown.count - 1, 0))
        // The row takes the height it's given: the children's heights are needed only when there's none (measuring
        // them at the widths of a minimum or maximum query lays the panels out at sizes they never take).
        if let height = proposal.height { return CGSize(width: proposal.width ?? width, height: height) }
        let height = zip(subviews, widths).map { s, w in
            w > 0 ? s.sizeThatFits(ProposedViewSize(width: w, height: nil)).height : 0
        }.max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = self.widths(for: bounds.width, subviews)
        var x = bounds.minX
        let session = subviews.indices.first { (subviews[$0][PanelWidth.self]?.upperBound ?? 0) == .infinity }
        var sessionX = bounds.minX
        for (i, (subview, width)) in zip(subviews, widths).enumerated() {
            if i == session { sessionX = x }
            // Maximized (`PanelCover`): over the Session's panel too, whose own width doesn't change.
            let covering = subview[PanelCoveringKey.self]
            let start = covering == .covers && session != nil ? sessionX : x
            if let leaving = subview[PanelLeaving.self], covering != .covers {
                subview.place(at: CGPoint(x: leaving.edge == .leading ? x - leaving.width : x, y: bounds.minY), anchor: .topLeading,
                              proposal: ProposedViewSize(width: leaving.width, height: bounds.height))
                continue
            }
            var kept: CGFloat?
            if case .covered(let width) = covering { kept = width }
            subview.place(at: CGPoint(x: start, y: covering?.hides == true ? bounds.maxY : bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: kept ?? x + width - start, height: bounds.height))
            if width > 0 { x += width + spacing }
        }
    }

    /// No alignment guides of its own: asked for one, a `Layout` places (and so lays out) all its children to find it, and
    /// its container asks on every frame of a slide.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout ()) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout ()) -> CGFloat? { nil }

    /// Each child's width in a row `available` wide.
    func widths(for available: CGFloat?, _ subviews: Subviews) -> [CGFloat] {
        let ranges = subviews.map { $0[PanelLeaving.self] == nil ? $0[PanelWidth.self] : 0...0 }
        let mins = zip(subviews, ranges).map { s, r in r?.lowerBound ?? s.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width }
        let maxes = zip(subviews, ranges).map { s, r in r?.upperBound ?? s.sizeThatFits(ProposedViewSize(width: .infinity, height: nil)).width }
        guard let available else { return maxes }
        let present = maxes.filter { $0 > 0 }.count
        var widths = mins
        var extra = available - spacing * CGFloat(max(present - 1, 0)) - mins.reduce(0, +)
        // Two panels sharing too little would both be useless: what makes one usable goes to the trailing one first.
        for j in subviews.indices.reversed() {
            let more = min(subviews[j][PanelUsableWidth.self], maxes[j]) - widths[j]
            guard more > 0, more <= extra else { continue }
            widths[j] += more
            extra -= more
        }
        // Bounded children first (panels beside the Session), then unbounded ones, each up to its maximum.
        let bounded = { (j: Int) in maxes[j] < .infinity }
        let order = subviews.indices.filter(bounded) + subviews.indices.filter { !bounded($0) }
        var i = 0
        while i < order.count, extra > 0 {
            // The children of one kind share what's left evenly, as far as their maximums allow.
            let kind = bounded(order[i])
            var group = order[i...].prefix { bounded($0) == kind }.map { $0 }
            i += group.count
            while extra > 0, !group.isEmpty {
                let share = extra / CGFloat(group.count)
                var used: CGFloat = 0
                group = group.filter { j in
                    let add = min(share, maxes[j] - widths[j])
                    widths[j] += add
                    used += add
                    return maxes[j] - widths[j] > 0.5
                }
                extra -= used
                if used < 0.5 { break }
            }
        }
        return widths
    }
}

/// A panel's narrowest and widest width in a `PanelRow`, so the row needn't measure it. It passes through
/// `AnyView` and modifiers, so a component sets it on its own view.
public struct PanelWidth: LayoutValueKey {
    public static let defaultValue: ClosedRange<CGFloat>? = nil
}

/// Set on a panel while it slides out, and on one kept while closed: the width it keeps, and the edge it leaves by.
struct PanelLeaving: LayoutValueKey, Equatable {
    var width: CGFloat
    var edge: HorizontalEdge
    static let defaultValue: PanelLeaving? = nil
}

/// The width below which a panel in a `PanelRow` is of no use (0: any width will do).
struct PanelUsableWidth: LayoutValueKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// A child's index in its horizontal `stack`: the order in which panels slide past each other.
    @Entry var panelPlace: Int = 0
}

public extension View {
    /// How narrow and how wide this panel gets in a horizontal `stack` (`PanelRow`): what its frame says, given
    /// without the row measuring its content. Set it after any `onGeometryChange`, which hides it from the row.
    /// `usable`: the width it needs to be of use, which it gets before panels share what's left.
    func panelWidth(_ range: ClosedRange<CGFloat>, usable: CGFloat = 0) -> some View {
        layoutValue(key: PanelWidth.self, value: range).layoutValue(key: PanelUsableWidth.self, value: usable)
    }
}
