import AppKit

/// Measures the rows a scroll is about to show, in what's left of a frame once it's on its way to the screen: decoding,
/// building and measuring a row as it came into view, together with showing it, took longer than a frame has. Only while the
/// transcript scrolls, and only the next few rows: it's never measured whole (ADR 0189).
@MainActor
final class TranscriptRowsAhead {
    /// How many rows past the ones on screen it goes.
    private static let reach = 8
    /// What a row needs left of the frame to be started, in seconds: measuring takes 3 ms on average, and nine in ten rows
    /// less than this.
    static let rowTime = 0.005
    /// A scroll rests when nothing more of it came for this long, in seconds: a slow one leaves frames out.
    static let rest = 0.1

    /// The next row to measure in the direction of the scroll, at most `reach` further; nil when they all are.
    var next: (_ reach: Int) -> Int? = { _ in nil }
    var measure: (Int) -> Void = { _ in }
    /// The rows a frame had time for were measured: the table hears about them together.
    var measured: (IndexSet) -> Void = { _ in }
    /// The scroll rests.
    var rested: () -> Void = {}
    weak var view: NSView?
    /// Tests have their own time.
    var now: () -> CFTimeInterval = CACurrentMediaTime

    /// The display's own clock, running only while the user scrolls. When a scroll is reported says nothing of the time left:
    /// after a long frame it's reported late, and a trackpad's outside AppKit's display cycle, before its frame is even drawn.
    private(set) var link: CADisplayLink?
    private var hasScrolled = false
    /// Of the last frame with a scroll in it.
    private var frameEnd = 0.0
    private var observer: CFRunLoopObserver?

    isolated deinit { link?.invalidate() }

    /// The user scrolled: after the frame that shows it there may be time.
    func scrolled() {
        hasScrolled = true
        if link == nil {
            link = view?.displayLink(target: Ticks(of: self), selector: #selector(Ticks.tick))
            link?.add(to: .main, forMode: .common)
        }
        link?.isPaused = false
    }

    /// The link's target, which it keeps: not the owner, or neither would ever go.
    @MainActor
    private final class Ticks: NSObject {
        private weak var owner: TranscriptRowsAhead?
        init(of owner: TranscriptRowsAhead) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) { owner?.frameBegan(until: link.targetTimestamp) }
    }

    /// `end`: when the next frame begins. The clock stops when the scroll rests.
    func frameBegan(until end: CFTimeInterval) {
        guard hasScrolled else {
            guard end - frameEnd > Self.rest else { return }
            link?.isPaused = true
            rested()
            return
        }
        hasScrolled = false
        frameEnd = end
        guard observer == nil else { return }
        // Before the run loop sleeps, the frame was committed: by AppKit's display cycle, which the tick is part of, or else by
        // Core Animation's own observer (2,000,000), which comes before this one.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 2_100_000) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.frameCommitted() }
        }
        self.observer = observer
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    private func frameCommitted() {
        observer = nil
        var rows = IndexSet()
        // A busy frame leaves the rows to the next one.
        while frameEnd - now() >= Self.rowTime, let row = next(Self.reach) {
            measure(row)
            rows.insert(row)
        }
        if !rows.isEmpty { measured(rows) }
    }
}
