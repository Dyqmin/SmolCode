import AppKit
import Layouts
import SwiftUI

/// Moving a Section by its header (ADR 0209). The header lifts off the list and follows the pointer up and down; every
/// Section folds, and the others make room where it will land. Not a system drag: that one drags a see-through copy
/// with a "copy" badge, and nothing in the list moves until the drop.
///
/// The list shows `order` while a drag runs; the Sections themselves only change on the drop.
@MainActor @Observable
final class SectionReorder {
    /// The Section that is lifted, until it has landed.
    private(set) var lifted: Int64?
    /// The Sections' order while one is lifted, with it in the place where it would land.
    private(set) var order: [Int64] = []
    /// The Sections shown without their rows meanwhile.
    private(set) var folded: Set<Int64> = []
    /// How far the list is moved down (or up), so folding it leaves the lifted Section's place under the pointer.
    private(set) var inset: CGFloat = 0
    /// The lifted header's top edge, from the top of the list's area.
    private(set) var top: CGFloat = 0
    /// Let go, and gliding to its place.
    private(set) var landing = false

    @ObservationIgnored private let motion: MotionSettings

    init(motion: MotionSettings) { self.motion = motion }

    /// From one folded header to the next.
    private var pitch: CGFloat { Theme.current.controls.bar + Theme.current.spacing.xs }
    /// The app's spring; nil with Reduce Motion.
    private var animation: Animation? { Theme.current.spring.animation(reduceMotion: motion.reduceMotion) }
    /// The list's area: the space `top` and the pointer are measured in.
    @ObservationIgnored weak var area: NSView?

    @ObservationIgnored private var start: [Int64] = []
    /// The Sections as they are, and what moves one to another's place.
    @ObservationIgnored var current: () -> [Int64] = { [] }
    /// The list row of a Section's header, with every open Section's rows showing.
    @ObservationIgnored var row: (Int64) -> Int? = { _ in nil }
    @ObservationIgnored var commit: (Int64, _ placeOf: Int64) -> Void = { _, _ in }
    /// Rows are about to show under the pointer.
    @ObservationIgnored var willReopen: () -> Void = {}
    @ObservationIgnored private weak var scroll: NSScrollView?
    /// The first header's top edge with the list scrolled to its top and no inset.
    @ObservationIgnored private var firstTop: CGFloat = 0
    /// From the pointer up to the lifted header's top edge.
    @ObservationIgnored private var grip: CGFloat = 0
    @ObservationIgnored private var pointer: CGFloat = 0
    @ObservationIgnored private var escape: Any?
    @ObservationIgnored private var edgeScroll: Task<Void, Never>?
    @ObservationIgnored private var settling: Task<Void, Never>?

    var isActive: Bool { lifted != nil }

    // MARK: The gesture

    /// A pan on the list's table: SwiftUI's `DragGesture` never starts in a List row on macOS, and `draggable` is the system
    /// drag. It only takes a press on a header, so clicks, Session drags and scrolling work as before.
    @ObservationIgnored private lazy var pan = HeaderPan(owner: self)
    @ObservationIgnored var headers: [Int64: Weak] = [:]
    struct Weak { weak var view: NSView? }

    /// A header appeared, with a view that has its frame.
    func register(_ id: Int64, _ view: NSView) {
        headers[id] = Weak(view: view)
        // Not during the list's own update, which this is called in.
        DispatchQueue.main.async { [self, weak view] in
            guard let table = view?.enclosingScrollView?.documentView, pan.view !== table else { return }
            pan.view?.removeGestureRecognizer(pan)
            table.addGestureRecognizer(pan)
        }
    }

    /// The header under a point of the window, but not its trailing button.
    fileprivate func header(at point: NSPoint) -> Int64? {
        headers.first { _, header in
            guard let view = header.view, view.window != nil else { return false }
            var frame = view.bounds
            frame.size.width -= pitch
            return frame.contains(view.convert(point, from: nil))
        }?.key
    }

    fileprivate func panned(_ pan: HeaderPan) {
        guard let area else { return }
        switch pan.state {
        case .began:
            guard let id = pan.header, let view = headers[id]?.view else { return }
            begin(id, header: view, pointer: area.convert(pan.location(in: nil), from: nil).y, moved: pan.translation(in: area).y)
        case .changed:
            guard lifted != nil, !landing else { return }
            pointer = area.convert(pan.location(in: nil), from: nil).y
            follow()
            scrollAtEdges()
        case .ended: land(cancelled: false)
        case .cancelled, .failed: land(cancelled: true)
        default: break
        }
    }

    private func begin(_ id: Int64, header: NSView, pointer: CGFloat, moved: CGFloat) {
        let sections = current()
        guard lifted == nil, let index = sections.firstIndex(of: id), let area,
              let scroll = header.enclosingScrollView, let table = scroll.documentView as? NSTableView,
              table.numberOfRows > 0 else { return }
        self.pointer = pointer
        let place = area.convert(header.bounds, from: header).minY
        grip = pointer - moved - place
        self.scroll = scroll
        let clip = area.convert(scroll.contentView.bounds, from: scroll.contentView).minY
        firstTop = clip + scroll.contentView.contentInsets.top + table.rect(ofRow: 0).minY + Self.headerInset
        start = sections
        top = pointer - grip
        withAnimation(animation) {
            lifted = id
            order = sections
            folded = Set(sections)
            inset = place - (firstTop + CGFloat(index) * pitch)
        }
        DispatchQueue.main.async { [weak self] in self?.scrollTo(0) }
        escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated { self?.land(cancelled: true) }
            return nil
        }
    }

    /// The header's fill starts this far inside its list row.
    static let headerInset: CGFloat = 3

    private func slot(_ index: Int) -> CGFloat {
        let offset = scroll.map { $0.contentView.bounds.minY + $0.contentView.contentInsets.top } ?? 0
        return firstTop + inset + CGFloat(index) * pitch - offset
    }

    /// Puts the header at the pointer, and the gap at the place nearest to it.
    private func follow() {
        guard let lifted, let area else { return }
        top = min(max(pointer - grip, 0), max(0, area.bounds.height - pitch))
        let nearest = Int(((top - slot(0)) / pitch).rounded())
        let index = min(max(nearest, 0), order.count - 1)
        guard let now = order.firstIndex(of: lifted), now != index else { return }
        withAnimation(animation) {
            order.remove(at: now)
            order.insert(lifted, at: index)
        }
    }

    private func land(cancelled: Bool) {
        guard let id = lifted, !landing else { return }
        stopTracking()
        let start = start
        let final = cancelled ? start : order
        let index = final.firstIndex(of: id) ?? 0
        withAnimation(animation) {
            landing = true
            order = final
            top = slot(index)
        }
        // Just past the spring's arrival: waiting until it has settled would hold the folded list up.
        let glide = animation == nil ? 0 : Theme.current.spring.arrival * 1.3
        settling = Task { [weak self] in
            try? await Task.sleep(for: .seconds(glide))
            guard !Task.isCancelled else { return }
            self?.settle(id, at: final == start ? nil : start[index])
        }
    }

    /// Drops the drag at once, when the list goes to another Workspace.
    func reset() {
        guard isActive else { return }
        stopTracking()
        settling?.cancel()
        lifted = nil
        landing = false
        folded = []
        inset = 0
    }

    private func stopTracking() {
        edgeScroll?.cancel()
        edgeScroll = nil
        if let escape { NSEvent.removeMonitor(escape) }
        escape = nil
    }

    /// The header is in its place: the Sections really move, and open again.
    private func settle(_ id: Int64, at place: Int64?) {
        willReopen()
        let before = headerTops()
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if let place { commit(id, place) }
            lifted = nil
            landing = false
            inset = 0
        }
        // One Section at a time, all before anything is drawn: AppKit warns about the List's reentrant updates when rows
        // appear in several places at once.
        for section in current() {
            layOut()
            withTransaction(transaction) { _ = folded.remove(section) }
        }
        folded = []
        layOut()
        if let table = scroll?.documentView as? NSTableView, let row = row(id), row < table.numberOfRows {
            table.scrollRowToVisible(row)
            layOut()
        }
        slideRows(from: before)
    }

    private func layOut() { area?.window?.contentView?.layoutSubtreeIfNeeded() }

    private func headerTops() -> [Int64: CGFloat] {
        guard let area else { return [:] }
        return headers.compactMapValues { header in
            header.view.flatMap { $0.window == nil ? nil : area.convert($0.bounds, from: $0).minY }
        }
    }

    /// Moves the rows from where their headers were to where they are now, and fades the Sessions in. The List animates
    /// rows that go, but puts new ones in at once, which would make everything under them jump.
    private func slideRows(from before: [Int64: CGFloat]) {
        guard let area, let table = scroll?.documentView as? NSTableView, 
              let spring = Theme.current.spring.caAnimation(keyPath: "position.y", reduceMotion: motion.reduceMotion)
        else { return }
        let after = headerTops()
        var rows: [(index: Int, view: NSTableRowView)] = []
        table.enumerateAvailableRowViews { view, index in rows.append((index, view)) }
        var moved: CGFloat = 0
        for row in rows.sorted(by: { $0.index < $1.index }) {
            let header = headers.first { $0.value.view?.isDescendant(of: row.view) == true }?.key
            if let header { moved = before[header].flatMap { old in after[header].map { old - $0 } } ?? 0 }
            guard let layer = row.view.layer else { continue }
            if moved != 0, let slide = spring.copy() as? CASpringAnimation {
                slide.isAdditive = true
                slide.fromValue = moved
                slide.toValue = 0
                layer.add(slide, forKey: "reopen")
            }
            if header == nil {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.duration = spring.settlingDuration / 2
                fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
                layer.add(fade, forKey: "reopenFade")
            }
        }
    }

    // MARK: Scrolling

    /// Near the list's top or bottom, brings the Sections beyond it into view while the pointer stays there.
    private func scrollAtEdges() {
        guard edgeScroll == nil, edgeStep != 0 else { return }
        edgeScroll = Task { [weak self] in
            while !Task.isCancelled, let self, self.edgeStep != 0, self.moveList(by: self.edgeStep) {
                self.follow()
                try? await Task.sleep(for: .milliseconds(16))
            }
            self?.edgeScroll = nil
        }
    }

    /// Points per frame: faster closer to the edge, negative at the top.
    private var edgeStep: CGFloat {
        guard let area, lifted != nil, !landing else { return 0 }
        let zone = pitch, fastest: CGFloat = 8
        if pointer < zone { return -fastest * min(1, (zone - pointer) / zone) }
        let bottom = area.bounds.height - pointer
        return bottom < zone ? fastest * min(1, (zone - bottom) / zone) : 0
    }

    /// False when there's nothing more on that side.
    private func moveList(by step: CGFloat) -> Bool {
        guard let area else { return false }
        if step < 0 {
            guard slot(0) < firstTop else { return false }
            if inset < 0 { inset = min(0, inset - step) } else { scrollBy(step) }
        } else {
            guard slot(order.count) > area.bounds.height else { return false }
            if inset > 0 { inset = max(0, inset - step) } else { scrollBy(step) }
        }
        return true
    }

    private func scrollBy(_ step: CGFloat) {
        guard let clip = scroll?.contentView else { return }
        scrollTo(clip.bounds.minY + clip.contentInsets.top + step)
    }

    private func scrollTo(_ offset: CGFloat) {
        guard let scroll else { return }
        let clip = scroll.contentView
        let most = (scroll.documentView?.frame.height ?? 0) - clip.bounds.height + clip.contentInsets.bottom
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(-clip.contentInsets.top, min(offset - clip.contentInsets.top, most))))
        scroll.reflectScrolledClipView(clip)
    }
}

private final class HeaderPan: NSPanGestureRecognizer, NSGestureRecognizerDelegate {
    private weak var owner: SectionReorder?
    /// The Section whose header the press is on.
    private(set) var header: Int64?

    init(owner: SectionReorder) {
        self.owner = owner
        super.init(target: nil, action: nil)
        target = self
        action = #selector(panned)
        delegate = self
        // The table would start its own tracking on the press.
        delaysPrimaryMouseButtonEvents = true
    }

    required init?(coder: NSCoder) { nil }

    @objc private func panned() { owner?.panned(self) }

    func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown else { return header != nil }
        header = owner?.isActive == true ? nil : owner?.header(at: event.locationInWindow)
        return header != nil
    }
}

/// A view behind a SwiftUI view, handed to `found` once it's in a window; transparent to the pointer.
struct ViewAnchor: NSViewRepresentable {
    let found: (NSView) -> Void

    final class Anchor: NSView {
        var found: (NSView) -> Void = { _ in }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { found(self) }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.found = found
        if view.window != nil { found(view) }
    }
}
