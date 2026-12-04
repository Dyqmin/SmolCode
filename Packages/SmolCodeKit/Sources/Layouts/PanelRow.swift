import SwiftUI

/// The Layout's horizontal `stack` (ADR 0112): like an `HStack`, but minimums hold. Every child first gets its
/// minimum width; then children with a bounded maximum (panels beside the Session: Files up to its remembered
/// width, the side chat's fixed width) get the extra space up to that maximum; what's left goes to the unbounded
/// ones (the Session's panel). An `HStack` splits space between flexible children evenly and lets the row
/// overflow the window instead. (Layout priority would say the same, but it doesn't pass through the component
/// registry's `AnyView`.) A child that draws nothing (a closed panel) gets no gap.
struct PanelRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = self.widths(for: proposal.width, subviews)
        let height = zip(subviews, widths).map { s, w in
            w > 0 ? s.sizeThatFits(ProposedViewSize(width: w, height: proposal.height)).height : 0
        }.max() ?? 0
        let shown = widths.filter { $0 > 0 }
        let width = shown.reduce(0, +) + spacing * CGFloat(max(shown.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: proposal.height ?? height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = self.widths(for: bounds.width, subviews)
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: bounds.height))
            if width > 0 { x += width + spacing }
        }
    }

    /// Each child's width in a row `available` wide.
    func widths(for available: CGFloat?, _ subviews: Subviews) -> [CGFloat] {
        let mins = subviews.map { $0.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width }
        let maxes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: .infinity, height: nil)).width }
        guard let available else { return maxes }
        let present = maxes.filter { $0 > 0 }.count
        var widths = mins
        var extra = available - spacing * CGFloat(max(present - 1, 0)) - mins.reduce(0, +)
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
