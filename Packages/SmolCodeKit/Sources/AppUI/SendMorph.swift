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
        /// The bubble's frame in the overlay's space, once its row is laid out.
        var to: CGRect?
    }

    private(set) var flight: Flight?
    /// The overlay's origin in SwiftUI's global space, to place the field's frame.
    @ObservationIgnored var origin: CGPoint = .zero
    /// A view filling the overlay, to place the bubble's frame from the transcript's AppKit cells.
    @ObservationIgnored weak var anchor: NSView?

    /// The real bubble stays hidden while its ghost flies.
    var hidesTarget: Bool { flight != nil }

    /// The composer sent `text` from a field at `frame` (SwiftUI global space).
    func takeOff(text: String, from frame: CGRect, radius: CGFloat) {
        guard frame.width > 0 else { return }
        let flight = Flight(text: text, from: frame.offsetBy(dx: -origin.x, dy: -origin.y), fromRadius: radius)
        self.flight = flight
        // A send that makes no prompt row (a slash command, a failed send) never lands: let go of it.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if self?.flight?.id == flight.id, self?.flight?.to == nil { self?.flight = nil }
        }
    }

    /// The pending prompt row laid out its bubble at `rect` in `host` (an AppKit cell's hosting view). Placed on the
    /// next turn of the run loop, after the table has scrolled to its end.
    func land(rect: CGRect, in host: NSView) {
        guard let id = flight?.id, flight?.to == nil, host.window != nil else { return }
        DispatchQueue.main.async { [weak self, weak host] in
            guard let self, let host, let anchor = self.anchor, host.window === anchor.window,
                  self.flight?.id == id, self.flight?.to == nil else { return }
            self.flight?.to = anchor.convert(rect, from: host)
        }
    }

    func finish(_ id: UUID) {
        if flight?.id == id { flight = nil }
    }
}

extension EnvironmentValues {
    /// Set on the pending prompt row while a message is in flight: its bubble reports its frame (in the row's
    /// hosting view) so the ghost knows where to land.
    @Entry var promptBubbleFrame: (@MainActor @Sendable (CGRect) -> Void)? = nil
}

/// The pending prompt row while a message may be in flight: hidden until the ghost lands, reporting its bubble.
struct SendMorphTarget: ViewModifier {
    let morph: SendMorph
    let host: @MainActor @Sendable () -> NSView?

    func body(content: Content) -> some View {
        content
            .environment(\.promptBubbleFrame) { [morph, host] rect in
                if let view = host() { morph.land(rect: rect, in: view) }
            }
            .opacity(morph.hidesTarget ? 0 : 1)
    }
}

/// Over the whole window, never hit-testable: the ghost of the message in flight.
struct SendMorphOverlay: View {
    let morph: SendMorph

    var body: some View {
        ZStack(alignment: .topLeading) {
            Anchor(morph: morph)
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

    private struct Anchor: NSViewRepresentable {
        let morph: SendMorph
        func makeNSView(context: Context) -> NSView { FlippedView() }
        func updateNSView(_ view: NSView, context: Context) { morph.anchor = view }
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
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
