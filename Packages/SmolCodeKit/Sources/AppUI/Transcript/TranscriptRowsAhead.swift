import AppKit

/// Measures the rows a scroll is about to show, one at a time, in what's left of a frame: decoding, building and measuring a
/// row as it came into view, together with showing it, took longer than a frame has. Only while the user scrolls, and only the
/// next few rows: a transcript is never measured whole (ADR 0189).
@MainActor
final class TranscriptRowsAhead {
    /// How many rows past the ones the table has made it goes.
    private static let reach = 8
    /// The part of a frame that may be gone when a row is started: what's left is about what a row takes.
    private static let latestStart = 0.5

    /// The next row to measure in the direction of the scroll, at most `reach` further; nil when they all are.
    var next: (_ reach: Int) -> Int? = { _ in nil }
    var measure: (Int) -> Void = { _ in }
    weak var view: NSView?

    private var frameBegan = 0.0
    private var observer: CFRunLoopObserver?

    /// The user scrolled: after this frame went to the screen there may be time.
    func scrolled() {
        frameBegan = CACurrentMediaTime()
        guard observer == nil else { return }
        // After Core Animation's own observer (2,000,000), which commits the frame.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 2_100_000) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.frameEnded() }
        }
        self.observer = observer
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    private func frameEnded() {
        observer = nil
        let frame = 1 / Double(max(view?.window?.screen?.maximumFramesPerSecond ?? 60, 60))
        // A busy frame leaves the rows to the next one; no scroll, no work.
        guard CACurrentMediaTime() - frameBegan < frame * Self.latestStart, let row = next(Self.reach) else { return }
        measure(row)
    }
}
