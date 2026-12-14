import AppKit
import Layouts
import SwiftUI

// A sent message lifts off the composer's field and lands as its bubble in the transcript (ADR 0159): the field's
// shape detaches, flies to the pending prompt row and rounds into the bubble on the one spring. The composer and
// the transcript are different layers (SwiftUI over an AppKit table), so the flight is drawn by an overlay over both
// while the real bubble stays hidden, and handed back to it when the ghost lands.

/// The one message in flight, if any. The composer starts it; the transcript's pending prompt row says where it
/// lands; `SendMorphOverlay` draws it.
@MainActor @Observable
final class SendMorph {
    struct Flight: Equatable {
        let id = UUID()
        /// What was typed: the ghost's text.
        let text: String
        /// The field's frame and corner radius, in the overlay's space.
        let from: CGRect
        let fromRadius: CGFloat
        /// The bubble's frame in the overlay's space, once its row has settled.
        var to: CGRect?
    }

    private(set) var flight: Flight?
    /// The overlay's origin in SwiftUI's global space: both ends are measured there.
    @ObservationIgnored var origin: CGPoint = .zero
    @ObservationIgnored private var spring: Animation?
    @ObservationIgnored private var latest: CGRect?
    @ObservationIgnored private var reports = 0
    @ObservationIgnored private weak var host: NSView?

    /// The real bubble stays hidden while its ghost flies: the pending prompt row, and the JSONL row with the same
    /// text if it replaces it before the ghost lands.
    func hides(_ text: String?) -> Bool {
        guard let flight else { return false }
        return text.map { $0.contains(flight.text) } ?? true
    }

    /// The composer sent `text` from a field at `frame` (SwiftUI global space).
    func takeOff(text: String, from frame: CGRect, radius: CGFloat, spring: Animation?) {
        guard frame.width > 0 else { return }
        let flight = Flight(text: text, from: frame.offsetBy(dx: -origin.x, dy: -origin.y), fromRadius: radius)
        self.flight = flight
        self.spring = spring
        latest = nil
        // A send that makes no prompt row (a slash command, a failed send) never lands: let go of it.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if self?.flight?.id == flight.id, self?.flight?.to == nil { self?.flight = nil }
        }
    }

    /// The pending prompt row's bubble is at `rect` in its row's space (`SendMorphTarget.space`, the cell's hosting
    /// view). It reports in bursts while the table lays out, some of them transient (a zero-width pass): once a burst
    /// has settled the ghost takes off, or turns toward it. Where the cell is in the window is asked of AppKit then,
    /// after the table has scrolled to its end (SwiftUI's global frames in a cell don't follow the table's scrolling).
    func land(rect: CGRect, in host: NSView) {
        guard let id = flight?.id else { return }
        latest = rect
        self.host = host
        reports += 1
        let report = reports
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(24)) { [weak self] in
            guard let self, self.reports == report, self.flight?.id == id, let rect = self.latest,
                  let target = self.inWindow(rect), self.flight?.to != target else { return }
            if self.flight?.to == nil {
                self.flight?.to = target
            } else {
                withAnimation(self.spring) { self.flight?.to = target }
            }
        }
    }

    /// `rect` in the host's space, in the overlay's: the window's, from its top edge (the overlay covers the hidden
    /// title bar too).
    private func inWindow(_ rect: CGRect) -> CGRect? {
        guard let host, let window = host.window, let content = window.contentView else { return nil }
        let r = content.convert(rect, from: host)
        return content.isFlipped ? r : CGRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height)
    }

    func finish(_ id: UUID) {
        if flight?.id == id { flight = nil }
    }
}

extension EnvironmentValues {
    /// Set on the pending prompt row while a message is in flight: its bubble reports its frame in the row's space
    /// (`SendMorphTarget.space`) so the ghost knows where to land.
    @Entry var promptBubbleFrame: (@MainActor @Sendable (CGRect) -> Void)? = nil
}

/// The pending prompt row while a message may be in flight, or the JSONL row of the last prompt (`text`): hidden
/// until the ghost lands, reporting its bubble.
struct SendMorphTarget: ViewModifier {
    /// The row's coordinate space: its cell's hosting view.
    static let space = "sendMorphRow"
    let morph: SendMorph
    var text: String? = nil
    let host: @MainActor @Sendable () -> NSView?

    func body(content: Content) -> some View {
        content
            .environment(\.promptBubbleFrame) { [morph, host] rect in
                if let view = host() { morph.land(rect: rect, in: view) }
            }
            .opacity(morph.hides(text) ? 0 : 1)
            .coordinateSpace(.named(Self.space))
    }
}

/// Over the whole window, never hit-testable: the ghost of the message in flight.
struct SendMorphOverlay: View {
    let morph: SendMorph

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let flight = morph.flight, let to = flight.to {
                SendMorphGhost(morph: morph, flight: flight, to: to).id(flight.id)
                    .transition(.identity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { morph.origin = $0 }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The message in flight: the field's shape, filled like the field, moving to the bubble's frame and corners while it
/// takes the bubble's wash and its text fades in. Hands over to the real bubble when the spring settles.
private struct SendMorphGhost: View {
    let morph: SendMorph
    let flight: SendMorph.Flight
    let to: CGRect
    @Environment(\.theme) private var theme
    @State private var landed = false

    var body: some View {
        let frame = landed ? to : flight.from
        let r = flight.fromRadius
        let bubble = theme.radius.bubble + theme.spacing.xs  // PromptBubble.shape's corners
        let radii = landed
            ? RectangleCornerRadii(topLeading: bubble, bottomLeading: bubble, bottomTrailing: theme.radius.small, topTrailing: bubble)
            : RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: r, topTrailing: r)
        let shape = UnevenRoundedRectangle(cornerRadii: radii, style: .continuous)
        let inset = EdgeInsets(top: theme.spacing.m, leading: theme.spacing.ml + theme.spacing.xxs,
                               bottom: theme.spacing.m, trailing: theme.spacing.ml + theme.spacing.xxs)
        ZStack(alignment: .topLeading) {
            shape.fill(theme.palette.color(\.field)).opacity(landed ? 0 : 1)
            shape.fill(Color.primary.opacity(0.08))
            Text(flight.text)
                .font(.reply(size: theme.type.prose))
                .lineSpacing(theme.type.proseLineSpacing - 2)
                .foregroundStyle(.primary)
                .frame(width: max(0, to.width - inset.leading - inset.trailing), alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(inset)
                .opacity(landed ? 1 : 0)
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .clipShape(shape)
        .position(x: frame.midX, y: frame.midY)
        .onAppear {
            withAnimation(theme.spring.animation(reduceMotion: false)) { landed = true } completion: {
                morph.finish(flight.id)
            }
        }
    }
}

