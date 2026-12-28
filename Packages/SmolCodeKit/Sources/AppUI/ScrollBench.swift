import AppKit
import AppCore
import QuartzCore

/// What showing the transcript's rows costs, counted while `ScrollBench` runs and at no other time.
@MainActor
enum ScrollCounters {
    static var isOn = false

    struct Counts {
        /// Rows' content found decoded, or read from the file and parsed again (`TranscriptModel.content`).
        var hits = 0, misses = 0, decode = 0.0
        /// Replies' text made from their Markdown (`ReplyTextCache`).
        var texts = 0, text = 0.0
        /// Rows measured by a sizer.
        var measured = 0, measure = 0.0
        /// Cells made, and all given a row; the table asking for them, decoding and measuring included.
        var made = 0, shown = 0, show = 0.0
    }
    static var counts = Counts()

    /// Runs `work`, adding its milliseconds to `time` while the benchmark counts.
    static func timing<T>(_ time: WritableKeyPath<Counts, Double>, _ work: () throws -> T) rethrows -> T {
        guard isOn else { return try work() }
        let start = CACurrentMediaTime()
        defer { counts[keyPath: time] += (CACurrentMediaTime() - start) * 1000 }
        return try work()
    }

    static func count(_ what: WritableKeyPath<Counts, Int>) { if isOn { counts[keyPath: what] += 1 } }
}

/// A debug benchmark of scrolling the open transcript (`-scrollBenchPath FILE`), from inside the app: a step on each display
/// frame, as far as the time since the last one says, at `-scrollBenchSpeed` points a second (default 4000). A few seconds
/// after launch, one after another:
/// - `first`: from the end to the top, onto rows never shown;
/// - `again`: the same way once more. A Session with more rows than `TranscriptModel.cacheLimit` decodes them all again;
/// - `back`: from the top to the end right after, as someone scrolling back does;
/// - `warm`: the last rows only, up and down, after a pass that isn't counted: decoded, measured and laid out before.
/// One line each goes to FILE: frames, missed ones, the times between frames, CPU time, and `ScrollCounters`.
/// `-scrollBenchQuit YES` quits the app after. `scripts/dev/perf scroll` runs it.
@MainActor
final class ScrollBench: NSObject {
    private static var started = false
    private static let warmRows = 100

    private struct Pass { var name: String; var up: Bool; var rows: Int?; var counted = true }
    private let path: String
    private let speed: Double
    private var passes: [Pass] = [
        Pass(name: "first", up: true), Pass(name: "again", up: true), Pass(name: "back", up: false),
        Pass(name: "", up: true, rows: warmRows, counted: false), Pass(name: "", up: false, rows: warmRows, counted: false),
        Pass(name: "warm-up", up: true, rows: warmRows), Pass(name: "warm-down", up: false, rows: warmRows),
    ]
    private var link: CADisplayLink?
    private var table: NSTableView?
    private var last = 0.0, frame = 1.0 / 120, cpu = 0.0, began = 0.0
    private var gaps: [Double] = []
    private var lines: [String] = []

    static func startIfAsked() {
        let d = UserDefaults.standard
        guard !started, let path = d.string(forKey: "scrollBenchPath") else { return }
        started = true
        let bench = ScrollBench(path: path, speed: d.double(forKey: "scrollBenchSpeed") > 0 ? d.double(forKey: "scrollBenchSpeed") : 4000)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { bench.run() }
    }

    private init(path: String, speed: Double) {
        self.path = path
        self.speed = speed
    }

    private func run() {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }), let view = window.contentView,
              let table = SwitchBench.transcript(in: view) else { write("error=no-transcript"); return }
        self.table = table
        ScrollCounters.isOn = true
        let link = view.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        start()
    }

    /// Waits a moment at the pass's start, so nothing of getting there counts.
    private func start() {
        guard let pass = passes.first else { finish(); return }
        began = 0
        if pass.name == "again" { scroll(to: end) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            self.gaps = []
            ScrollCounters.counts = .init()
            self.cpu = SwitchBench.cpuMilliseconds()
            self.last = 0
            self.began = CACurrentMediaTime()
        }
    }

    private var clip: NSClipView? { table?.enclosingScrollView?.contentView }
    private var top: CGFloat { -(table?.enclosingScrollView?.contentInsets.top ?? 0) }
    private var end: CGFloat {
        guard let table, let scroll = table.enclosingScrollView else { return 0 }
        return max(top, table.frame.maxY - scroll.contentView.bounds.height + scroll.contentInsets.bottom)
    }

    private func scroll(to y: CGFloat) {
        guard let clip, let scroll = table?.enclosingScrollView else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard began > 0, let pass = passes.first, let table, let clip else { return }
        let now = link.timestamp
        frame = max(link.targetTimestamp - link.timestamp, 1.0 / 240)
        defer { last = now }
        guard last > 0 else { return }
        gaps.append((now - last) * 1000)
        // From where the view is: rows that get their own height move it.
        let y = clip.bounds.minY + (pass.up ? -1 : 1) * (now - last) * speed
        let limit = pass.up ? pass.rows.map { max(top, table.rect(ofRow: max(0, table.numberOfRows - $0)).minY) } ?? top : end
        let done = pass.up ? y <= limit : y >= limit
        scroll(to: done ? limit : y)
        guard done || now - began > 60 else { return }
        report(pass)
        passes.removeFirst()
        start()
    }

    private func report(_ pass: Pass) {
        guard pass.counted else { return }
        let c = ScrollCounters.counts, sorted = gaps.sorted(), used = SwitchBench.cpuMilliseconds() - cpu
        func at(_ share: Double) -> Double { sorted.isEmpty ? 0 : sorted[Int(Double(sorted.count - 1) * share)] }
        let missed = gaps.reduce(0) { $0 + max(Int(($1 / 1000 / frame).rounded()) - 1, 0) }
        lines.append(String(format: "%@ frames=%d missed=%d (%.1f%%) p50_ms=%.1f p95_ms=%.1f p99_ms=%.1f longest_ms=%.0f cpu_ms=%.0f shown=%d cells_made=%d show_ms=%.0f hits=%d misses=%d decode_ms=%.0f texts=%d text_ms=%.0f measured=%d measure_ms=%.0f",
                            pass.name, gaps.count, missed, Double(missed) / Double(max(gaps.count + missed, 1)) * 100, at(0.5), at(0.95), at(0.99), sorted.last ?? 0,
                            used, c.shown, c.made, c.show, c.hits, c.misses, c.decode, c.texts, c.text, c.measured, c.measure))
    }

    private func finish() {
        link?.invalidate()
        link = nil
        ScrollCounters.isOn = false
        write(lines.joined(separator: "\n"))
        if UserDefaults.standard.bool(forKey: "scrollBenchQuit") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { AppLifecycleDelegate.quit() }
        }
    }

    private func write(_ text: String) {
        FileManager.default.createFile(atPath: path, contents: Data((text + "\n").utf8))
    }
}
