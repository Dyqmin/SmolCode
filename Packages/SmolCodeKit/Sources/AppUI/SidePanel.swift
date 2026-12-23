import AppCore
import Layouts
import SwiftUI

/// The surface of every panel beside the Session (the side pane, Debug; ADRs 0193, 0202): its background, the line at its leading
/// edge, and what it says when there's no room. `PanelShell` places it, slides it and resizes it; the content knows nothing about
/// the window, so it could be shown anywhere else.
///
/// To add a panel: a `ComponentID`, a component registered with a `SidePanelSpec` whose view is a `SidePanel`, and a place in
/// default-layout.json's horizontal stack. `ToggleState.panel(id)` opens it; its place comes from the Layout.
///
/// A resize changes state here only when it crosses `minWidth`.
struct SidePanel<Content: View>: View {
    /// For VoiceOver.
    let title: String
    /// Below this the panel says there's no room instead of squeezing its content.
    var minWidth: CGFloat = 280
    @ViewBuilder let content: Content
    @State private var tooNarrow = false

    var body: some View {
        ContentPanel {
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
        .overlay(alignment: .leading) {
            Hairline(axis: .vertical).padding(.top, TitleBar.height).allowsHitTesting(false)
        }
        .onGeometryChange(for: Bool.self) { [minWidth] in $0.size.width < minWidth } action: { tooNarrow = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}
