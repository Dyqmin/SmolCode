import AppKit
import QuartzCore

/// A debug benchmark of a window's live resize (`-resizeBenchPath FILE`). A few seconds after launch it starts a live
/// resize the way dragging the window's edge does (AppKit's own `_startLiveResize`: views see `inLiveResize` and the
/// live resize notifications, but no mouse events are sent), narrows the window by `-resizeBenchDelta` points (default
/// 500) and widens it back, twice, in `-resizeBenchSteps` steps (default 240), one per display frame, then ends the
/// resize at a width it never had, as a real one does. `-resizeBenchWidth W` first gives the window that width (not
/// live). Each step is timed from the frame change to the committed display (`layout_ms`: the frame change and its
/// layout; `commit_ms`: drawing and the commit), which decides whether the window's edge keeps up with the pointer;
/// `end_ms` is the end of the resize. `-resizeBenchEnds N` instead times the ends of N short resizes (eight steps
/// each, ending at a new width): `call_ms` the end itself, `mean_end_ms` with its commit. One line of results goes to
/// FILE; `-resizeBenchQuit YES` quits the app after.
/// `scripts/dev/perf resize` runs it.
@MainActor
final class ResizeBench: NSObject {
    private static var started = false
    private let path: String
    private weak var window: NSWindow?
    private var link: CADisplayLink?
    private var start = NSRect.zero
    private var steps = 240, delta: CGFloat = 500
    private var step = 0
    private var times: [Double] = [], layoutTimes: [Double] = []
    private var cpuStart: Double = 0

    static func startIfAsked() {
        guard !started, let path = UserDefaults.standard.string(forKey: "resizeBenchPath") else { return }
        started = true
        let bench = ResizeBench(path: path)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { bench.run() }
    }

    private init(path: String) {
        self.path = path
        let d = UserDefaults.standard
        if d.integer(forKey: "resizeBenchSteps") > 0 { steps = d.integer(forKey: "resizeBenchSteps") }
        if d.double(forKey: "resizeBenchDelta") > 0 { delta = d.double(forKey: "resizeBenchDelta") }
    }

    private func run() {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }), let view = window.contentView,
              window.responds(to: Selector(("_startLiveResize"))) else {
            write("error=no-window"); return
        }
        self.window = window
        let width = UserDefaults.standard.double(forKey: "resizeBenchWidth")
        if width > 0, abs(window.frame.width - width) > 0.5 {
            var frame = window.frame
            frame.size.width = width
            window.setFrame(frame, display: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.begin(window, view) }
        } else {
            begin(window, view)
        }
    }

    private func begin(_ window: NSWindow, _ view: NSView) {
        let ends = UserDefaults.standard.integer(forKey: "resizeBenchEnds")
        if ends > 0 { repeatEnds(window, ends); return }
        start = window.frame
        cpuStart = Self.cpuMilliseconds()
        window.perform(Selector(("_startLiveResize")))
        let link = view.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let window else { link.invalidate(); return }
        guard step < steps else { finish(window); return }
        let phase = Double(step + 1) / Double(steps) * 4 * .pi
        var frame = start
        frame.size.width = (start.width - delta * (1 - cos(phase)) / 2).rounded()
        let t0 = CACurrentMediaTime()
        window.setFrame(frame, display: true)
        let t1 = CACurrentMediaTime()
        CATransaction.flush()
        times.append((CACurrentMediaTime() - t0) * 1000)
        layoutTimes.append((t1 - t0) * 1000)
        step += 1
    }

    private func finish(_ window: NSWindow) {
        link?.invalidate()
        link = nil
        let cpu = Self.cpuMilliseconds() - cpuStart
        // The resize ends at a width it never had, so the end pays for what isn't measured yet.
        var last = start
        last.size.width -= 37
        window.setFrame(last, display: true)
        let t0 = CACurrentMediaTime()
        window.perform(Selector(("_endLiveResize")))
        CATransaction.flush()
        let end = (CACurrentMediaTime() - t0) * 1000
        let sorted = times.sorted()
        func pct(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
        let n = Double(max(times.count, 1))
        let mean = times.reduce(0, +) / n, layout = layoutTimes.reduce(0, +) / n
        write(String(format: "steps=%d mean_ms=%.2f p50_ms=%.2f p90_ms=%.2f p99_ms=%.2f max_ms=%.1f layout_ms=%.2f commit_ms=%.2f over8=%d over16=%d cpu_ms=%.0f end_ms=%.1f width=%.0f delta=%.0f",
                     times.count, mean, pct(0.5), pct(0.9), pct(0.99), sorted.last ?? 0, layout, mean - layout,
                     times.filter { $0 > 8.33 }.count, times.filter { $0 > 16.7 }.count, cpu, end, start.width, delta))
        if UserDefaults.standard.bool(forKey: "resizeBenchQuit") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
        }
    }

    private func repeatEnds(_ window: NSWindow, _ count: Int) {
        var ends: [Double] = [], calls: [Double] = []
        let base = window.frame
        func round(_ i: Int) {
            guard i < count else {
                let sorted = ends.sorted()
                write(String(format: "ends=%d mean_end_ms=%.2f p50=%.2f max=%.2f call_ms=%.2f", ends.count, ends.reduce(0, +) / Double(ends.count), sorted[sorted.count / 2], sorted.last ?? 0, calls.reduce(0, +) / Double(calls.count)))
                if UserDefaults.standard.bool(forKey: "resizeBenchQuit") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) } }
                return
            }
            window.perform(Selector(("_startLiveResize")))
            var frame = base
            for k in 1...8 {
                frame.size.width = base.width - CGFloat(k * 9 + i % 7)
                window.setFrame(frame, display: true)
                CATransaction.flush()
            }
            frame.size.width = base.width - CGFloat(80 + i % 13)  // a width it never had
            window.setFrame(frame, display: true)
            let t0 = CACurrentMediaTime()
            window.perform(Selector(("_endLiveResize")))
            let t1 = CACurrentMediaTime()
            CATransaction.flush()
            ends.append((CACurrentMediaTime() - t0) * 1000)
            calls.append((t1 - t0) * 1000)
            window.setFrame(base, display: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { round(i + 1) }
        }
        round(0)
    }

    private func write(_ line: String) {
        FileManager.default.createFile(atPath: path, contents: Data((line + "\n").utf8))
    }

    /// The process's user and system CPU time so far.
    private static func cpuMilliseconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func ms(_ t: timeval) -> Double { Double(t.tv_sec) * 1000 + Double(t.tv_usec) / 1000 }
        return ms(usage.ru_utime) + ms(usage.ru_stime)
    }
}
