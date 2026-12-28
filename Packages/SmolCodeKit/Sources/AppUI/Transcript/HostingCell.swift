import AppKit
import SwiftUI

/// A reusable table cell hosting one SwiftUI row view.
final class HostingCell: NSTableCellView {
    private let host = NSHostingView(rootView: AnyView(EmptyView()))

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        ScrollCounters.count(\.made)
        self.identifier = identifier
        // While a row's height animates (a tool run expanding), its content is taller than the cell: clipped, it
        // is revealed as the row grows instead of drawing over the rows below.
        clipsToBounds = true
        // The table gives the row its height (`heightOfRow`) and the host fills the cell by its frame: no constraints
        // and no intrinsic size, which SwiftUI otherwise recomputed (and Auto Layout re-solved) for every visible row
        // on every frame of a resize.
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { nil }

    /// Flipped, so the content hangs from the cell's top while its height animates. Unflipped, it hung from the
    /// bottom: an expanding row's header slid in from above the clip instead of staying put.
    nonisolated override var isFlipped: Bool { true }

    /// Top-aligned: SwiftUI centers content that doesn't fit its frame, so while a row's height animated the row
    /// jumped (up when it expanded, down when it collapsed) and slid back as the spring settled.
    func set<V: View>(_ view: V) { host.rootView = AnyView(view.frame(maxHeight: .infinity, alignment: .top)) }
}
