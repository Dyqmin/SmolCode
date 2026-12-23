import AppCore
import Layouts
import SwiftUI

/// The container of every panel beside the Session (the side pane, Debug; ADRs 0193, 0194): it slides, resizes from its
/// leading edge, remembers its width, gives way in a narrow window and is gone while closed. The content knows nothing
/// about the window, so it could be shown anywhere else.
///
/// To add a panel: a `ComponentID`, a component whose view is a `SidePanel` around the content, and a place in
/// default-layout.json's horizontal stack. `ToggleState.panel(id)` opens it; its place comes from the Layout.
///
/// What it guarantees, so that no panel has to: nothing is laid out per frame of a slide, the row never measures the
/// content at widths it doesn't get, and a resize changes state here only when it crosses `minWidth`.
struct SidePanel<Content: View>: View {
    let id: ComponentID
    /// For VoiceOver.
    let title: String
    /// What the resize handle allows; the row may give less.
    let range: ClosedRange<Double>
    /// Below this the panel says there's no room instead of squeezing its content.
    let minWidth: CGFloat
    /// Set for a panel that can be maximized (the side pane).
    let cover: PanelCover?
    @ViewBuilder let content: Content
    /// Remembered as "<id>Width".
    @AppStorage private var width: Double
    @State private var tooNarrow = false
    @Environment(ToggleState.self) private var toggles

    init(_ id: ComponentID, title: String, defaultWidth: Double, range: ClosedRange<Double>, minWidth: CGFloat = 280,
         cover: PanelCover? = nil, @ViewBuilder content: () -> Content) {
        self.id = id
        self.title = title
        self.range = range
        self.minWidth = minWidth
        self.cover = cover
        self.content = content()
        _width = AppStorage(wrappedValue: defaultWidth, "\(id.rawValue)Width")
    }

    var body: some View {
        let covering = cover?.covering == true
        SlidingPanel(open: toggles.panel(id).open, width: 0...max(0, width), usable: minWidth, cover: cover) {
            // Maximized, it's what the panels sliding on both sides uncover.
            ContentPanel(leading: covering ? toggles.sidebarSlides.distance : 0, trailing: covering ? toggles.slides.distance : 0) {
                content
                    // Too narrow: kept (its scroll positions, its tasks) at one width, so a resize doesn't lay it out.
                    .frame(width: tooNarrow ? minWidth : nil)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .opacity(tooNarrow ? 0 : 1)
                    .disabled(tooNarrow)
                    // Not `accessibilityHidden(false)` otherwise: that shows what the content hides itself (a hidden tab).
                    .accessibilityHidden(true, isEnabled: tooNarrow)
                    .overlay {
                        if tooNarrow {
                            // In a sliver only the symbol: the text would break inside its words.
                            ViewThatFits(in: .horizontal) {
                                ContentUnavailableView("Not enough room", systemImage: "arrow.left.and.right",
                                                       description: Text("Widen the window or hide the sidebar (⌘B)."))
                                    .frame(minWidth: minWidth / 2, idealWidth: minWidth / 2, maxWidth: .infinity)
                                Image(systemName: "arrow.left.and.right").foregroundStyle(.textSecondary)
                                    .accessibilityLabel("Not enough room")
                            }
                        }
                    }
            }
            .frame(minWidth: 0, maxWidth: covering ? .infinity : width)
            .onGeometryChange(for: Bool.self) { [minWidth] in $0.size.width < minWidth } action: { tooNarrow = $0 }
            .panelResizeEdge(width: $width, range: range, enabled: !covering)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
        }
    }
}
