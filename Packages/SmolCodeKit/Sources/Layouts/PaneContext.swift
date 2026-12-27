import AppKit
import SwiftUI

/// What a pane's views know of its place in the window, and what the shell needs from them (ADR 0202).
@MainActor @Observable
public final class PaneContext {
    /// The pane is at the window's leading edge, where the window's controls are, or at its trailing one, where the side pane's
    /// toggle is. During a slide: as it will be at the end.
    public internal(set) var atLeadingEdge = false
    public internal(set) var atTrailingEdge = false

    /// Where, in a pane this wide, the content starts that a slide keeps in step with; nil is the pane's leading edge.
    @ObservationIgnored var reference: (@Sendable (CGFloat) -> CGFloat)?
    @ObservationIgnored fileprivate let views = NSHashTable<SlideAnchorView>.weakObjects()

    init() {}

    var anchors: [SlideAnchorView] { views.allObjects.filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor } }
}

extension EnvironmentValues {
    /// The pane a view is in; nil outside a `PanelShell`.
    @Entry public var pane: PaneContext? = nil
}

/// Content that doesn't move with its pane when panels slide: the shell sees where it was on screen and where the finished layout
/// has it, and moves it between the two. For what's centered or at a trailing edge; everything else needs nothing.
/// It's a hosting view of its own: SwiftUI's environment reaches it, preferences don't leave it.
public struct SlideAnchor<Content: View>: NSViewRepresentable {
    let sizing: SlideAnchorSizing
    /// At the pane's leading edge, but not at a fixed distance from it (it makes room for the window's controls).
    let leading: Bool
    let content: Content

    public init(_ sizing: SlideAnchorSizing = .ideal, leading: Bool = false, @ViewBuilder content: () -> Content) {
        self.sizing = sizing
        self.leading = leading
        self.content = content()
    }

    public func makeNSView(context: Context) -> SlideAnchorView {
        let view = SlideAnchorView(root(context), sizing: sizing, leading: leading)
        context.environment.pane?.views.add(view)
        return view
    }

    public func updateNSView(_ view: SlideAnchorView, context: Context) { view.set(root(context)) }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: SlideAnchorView, context: Context) -> CGSize? {
        nsView.size(for: proposal)
    }

    private func root(_ context: Context) -> AnyView { AnyView(content.environment(handedDownFrom: context.environment)) }
}

extension View {
    /// `outer` for the content of a hosting view of its own, except for whether accessibility is on: that stays the hosting view's.
    /// SwiftUI turns it on when something first asks, without an update here, so a copied "off" kept the content out of the
    /// accessibility tree (VoiceOver found neither the Session's title nor the bar's buttons).
    public func environment(handedDownFrom outer: EnvironmentValues) -> some View {
        transformEnvironment(\.self) { own in
            let accessibility = own.accessibilityEnabled
            own = outer
            own.accessibilityEnabled = accessibility
        }
    }
}

/// How big an anchor is.
public enum SlideAnchorSizing {
    /// As wide as its content likes to be, or less when there's no room. Its content is measured only when it changes.
    case ideal
    /// Measured at each size it's offered.
    case fitting
    /// All it's offered.
    case fills
}

public final class SlideAnchorView: NSView {
    private let host: NSHostingController<AnyView>
    private let sizing: SlideAnchorSizing
    let leading: Bool
    /// The content's own size, until the content changes.
    private var ideal: CGSize?

    init(_ root: AnyView, sizing: SlideAnchorSizing, leading: Bool) {
        self.leading = leading
        host = AnchorHost(rootView: root)
        self.sizing = sizing
        super.init(frame: .zero)
        wantsLayer = true
        host.safeAreaRegions = []
        host.sizingOptions = sizing == .fills ? [] : [.intrinsicContentSize]
        host.view.autoresizingMask = [.width, .height]
        addSubview(host.view)
        (host as? AnchorHost)?.resized = { [weak self] in
            self?.ideal = nil
            self?.invalidateIntrinsicContentSize()
        }
    }

    required init?(coder: NSCoder) { nil }

    nonisolated public override var isFlipped: Bool { true }  // `nonisolated`: see `PanelShellView`
    public override var intrinsicContentSize: NSSize { sizing == .fills ? NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) : host.view.intrinsicContentSize }

    func set(_ root: AnyView) {
        ideal = nil
        host.rootView = root
    }

    func size(for proposal: ProposedViewSize) -> CGSize {
        if sizing == .fills { return proposal.replacingUnspecifiedDimensions() }
        let ideal = self.ideal ?? host.view.intrinsicContentSize
        self.ideal = ideal
        if sizing == .ideal { return CGSize(width: min(ideal.width, proposal.width ?? .infinity), height: ideal.height) }
        let size = host.sizeThatFits(in: CGSize(width: proposal.width ?? ideal.width, height: proposal.height ?? ideal.height))
        return CGSize(width: size.width.isFinite ? size.width : ideal.width, height: size.height.isFinite ? size.height : ideal.height)
    }
}

/// Says when its content's own size changes, so SwiftUI measures the anchor again.
private final class AnchorHost: NSHostingController<AnyView> {
    var resized: (() -> Void)?
    private var last: CGSize = .zero

    override func viewDidLayout() {
        super.viewDidLayout()
        let size = view.intrinsicContentSize
        guard size != last else { return }
        last = size
        resized?()
    }
}

/// Tells the shell where the pane's readable column starts (`PaneContext.reference`).
struct SlideReference: NSViewRepresentable {
    let leading: @Sendable (CGFloat) -> CGFloat

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { context.environment.pane?.reference = leading }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }
}
