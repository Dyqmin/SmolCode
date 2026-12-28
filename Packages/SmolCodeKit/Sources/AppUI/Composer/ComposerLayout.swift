import AppKit
import Layouts
import SwiftUI

/// The composer field's three parts (attach, text, trailing buttons): one row, or with `multiline` the text
/// on its own row above the buttons (attach leading, the rest trailing).
struct ComposerFieldLayout: Layout {
    var multiline: Bool
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        guard subviews.count == 3 else { return CGSize(width: width, height: 0) }
        let lead = subviews[0].sizeThatFits(.unspecified), trail = subviews[2].sizeThatFits(.unspecified)
        if multiline {
            let text = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
            return CGSize(width: width, height: text.height + spacing + max(lead.height, trail.height))
        }
        let textWidth = max(0, width - lead.width - trail.width - spacing * 2)
        let text = subviews[1].sizeThatFits(ProposedViewSize(width: textWidth, height: nil))
        return CGSize(width: width, height: max(text.height, lead.height, trail.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let lead = subviews[0].sizeThatFits(.unspecified), trail = subviews[2].sizeThatFits(.unspecified)
        if multiline {
            let text = subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            subviews[1].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: text.height))
            let rowY = bounds.minY + text.height + spacing
            let rowH = max(lead.height, trail.height)
            subviews[0].place(at: CGPoint(x: bounds.minX, y: rowY + (rowH - lead.height) / 2), proposal: .unspecified)
            subviews[2].place(at: CGPoint(x: bounds.maxX - trail.width, y: rowY + (rowH - trail.height) / 2), proposal: .unspecified)
            return
        }
        let textWidth = max(0, bounds.width - lead.width - trail.width - spacing * 2)
        let text = subviews[1].sizeThatFits(ProposedViewSize(width: textWidth, height: nil))
        // Buttons stay at the bottom as the text grows upward.
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.maxY - lead.height), proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: bounds.minX + lead.width + spacing, y: bounds.maxY - text.height),
                          proposal: ProposedViewSize(width: textWidth, height: text.height))
        subviews[2].place(at: CGPoint(x: bounds.maxX - trail.width, y: bounds.maxY - trail.height), proposal: .unspecified)
    }
}

/// Where the composer sits: the Session's in the readable column over a fade, the floating one as wide as it's given.
struct ComposerPlace: ViewModifier {
    let floating: Bool
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        if floating {
            content
        } else {
            content
                // The transcript fades out behind the composer instead of running under the controls (ADR 0103): the
                // panel's color, from clear at the top of the fade to solid at the field, across the column and its
                // margins, down to the panel's edge. Not hit-testable, so the transcript above stays clickable.
                .background {
                    ComposerFade(height: theme.spacing.xl)
                        .padding(.horizontal, -theme.spacing.xl)
                        .padding(.top, -theme.spacing.xl)
                        .padding(.bottom, -theme.spacing.s)
                        .allowsHitTesting(false)
                }
                .readableColumn(theme)
                // The controls under the field sit centered between the field and the panel's edge (ADR 0103).
                .padding(.bottom, theme.spacing.s)
                // Room for the fade, counted in the composer's height so a transcript at its end ends above it.
                .padding(.top, theme.spacing.xl)
        }
    }
}

/// The field's own surface; the floating composer's is around all of it.
struct ComposerFieldSurface: ViewModifier {
    let floating: Bool
    let radius: CGFloat
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        // An opaque field with a hairline edge, the largest rounded shape (ADRs 0092, 0100).
        if floating { content } else { content.fieldSurface(theme, radius: radius) }
    }
}

/// Behind the composer: the content panel's color, fading in over `height` at the top, then solid.
private struct ComposerFade: View {
    let height: CGFloat
    @Environment(\.theme) private var theme

    var body: some View {
        let panel = theme.surface == .ink ? theme.palette.color(\.content) : Color(nsColor: .textBackgroundColor)
        VStack(spacing: 0) {
            LinearGradient(colors: [panel.opacity(0), panel.opacity(0.85), panel], startPoint: .top, endPoint: .bottom)
                .frame(height: height)
            panel
        }
    }
}
