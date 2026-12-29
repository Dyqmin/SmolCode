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
        /// How long each row took to give the table (`show`), one by one.
        var rows: [Double] = []
    }
    static var counts = Counts()

    /// A row given to the table.
    static func row<T>(_ work: () -> T) -> T {
        guard isOn else { return work() }
        let before = counts.show
        defer { counts.rows.append(counts.show - before) }
        counts.shown += 1
        return timing(\.show, work)
    }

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
/// `-scrollBenchPasses first,back,...` runs others, or in another order; each starts from its own end of the transcript.
/// One line each goes to FILE: frames, missed ones and how many of those had a new row in them, the times between frames, CPU
/// time, what the rest of the Mac used meanwhile (`others`, of all cores: a pass next to a busy one says nothing about the
/// app), its heat, the app's memory, and `ScrollCounters`. A pass that didn't get to its end in a minute says `INVALID`, and so
/// does one during which another app was in front (`front=NO`; a system alert is enough): macOS then runs this one slowly, and it
/// misses half of its frames. `-scrollBenchPointer YES` puts the pointer over the transcript first, as someone scrolling has it.
/// `-scrollBenchQuit YES` quits the app after. `scripts/dev/perf scroll` runs it.
@MainActor
final class ScrollBench: NSObject {
    private static var started = false
    private static let warmRows = 100

    private struct Pass { var name: String; var up: Bool; var rows: Int?; var counted = true }
    private let path: String
    private let speed: Double
    private var passes: [Pass]
    private static func passes(_ name: String) -> [Pass] {
        switch name {
        case "first", "again": [Pass(name: name, up: true)]
        case "back": [Pass(name: name, up: false)]
        case "warm": [
            Pass(name: "", up: true, rows: warmRows, counted: false), Pass(name: "", up: false, rows: warmRows, counted: false),
            Pass(name: "warm-up", up: true, rows: warmRows), Pass(name: "warm-down", up: false, rows: warmRows),
        ]
        default: []
        }
    }
    private var link: CADisplayLink?
    private var table: NSTableView?
    private var last = 0.0, cpu = 0.0, began = 0.0, ticks = (busy: 0.0, all: 0.0)
    /// The time since the frame before, the frames missed in it, and whether a row was given to the table in it.
    private var gaps: [(ms: Double, missed: Int, row: Bool)] = []
    private var shown = 0
    private var inFront = true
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
        passes = (UserDefaults.standard.string(forKey: "scrollBenchPasses") ?? "first,again,back,warm").split(separator: ",").flatMap { Self.passes(String($0)) }
    }

    private func run() {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }), let view = window.contentView,
              let table = SwitchBench.transcript(in: view) else { write("error=no-transcript"); return }
        self.table = table
        if UserDefaults.standard.bool(forKey: "scrollBenchPointer"), let clip, let screen = NSScreen.screens.first {
            let middle = window.convertPoint(toScreen: clip.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.midY), to: nil))
            CGWarpMouseCursorPosition(CGPoint(x: middle.x, y: screen.frame.maxY - middle.y))
        }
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
        scroll(to: pass.up ? end : pass.rows.flatMap(rowTop) ?? top)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            self.gaps = []
            ScrollCounters.counts = .init()
            self.cpu = SwitchBench.cpuMilliseconds()
            self.last = 0
            self.shown = 0
            self.inFront = true
            self.ticks = Self.systemTicks()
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
        guard began > 0, let pass = passes.first, let clip else { return }
        let now = link.timestamp
        defer { last = now }
        inFront = inFront && NSApp.isActive
        guard last > 0 else { return }
        // By this frame's own length: a display changes its rate as it likes.
        let frame = max(link.targetTimestamp - link.timestamp, 1.0 / 240)
        gaps.append(((now - last) * 1000, max(Int(((now - last) / frame).rounded()) - 1, 0), ScrollCounters.counts.shown > shown))
        shown = ScrollCounters.counts.shown
        // From where the view is: rows that get their own height move it.
        let y = clip.bounds.minY + (pass.up ? -1 : 1) * (now - last) * speed
        let limit = pass.up ? pass.rows.flatMap(rowTop) ?? top : end
        let done = pass.up ? y <= limit : y >= limit
        scroll(to: done ? limit : y)
        guard done || now - began > 60 else { return }
        report(pass, valid: done)
        passes.removeFirst()
        start()
    }

    /// Where the last `count` rows start.
    private func rowTop(_ count: Int) -> CGFloat? {
        table.map { max(top, $0.rect(ofRow: max(0, $0.numberOfRows - count)).minY) }
    }

    /// All cores' time since the start, busy and altogether.
    private static func systemTicks() -> (busy: Double, all: Double) {
        var info = host_cpu_load_info(), count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        let t = info.cpu_ticks, busy = Double(t.0) + Double(t.1) + Double(t.3)
        return (busy, busy + Double(t.2))
    }

    private static func megabytes() -> Double {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return Double(info.phys_footprint) / 1_048_576
    }

    private func report(_ pass: Pass, valid: Bool) {
        guard pass.counted else { return }
        let c = ScrollCounters.counts, used = SwitchBench.cpuMilliseconds() - cpu
        func at(_ share: Double, _ sorted: [Double]) -> Double { sorted.isEmpty ? 0 : sorted[Int(Double(sorted.count - 1) * share)] }
        let times = gaps.map(\.ms).sorted(), rows = c.rows.sorted()
        let missed = gaps.reduce(0) { $0 + $1.missed }, withRow = gaps.reduce(0) { $0 + ($1.row ? $1.missed : 0) }
        let now = Self.systemTicks(), cores = Double(ProcessInfo.processInfo.activeProcessorCount)
        let others = (now.busy - ticks.busy) / max(now.all - ticks.all, 1) * 100 - used / 1000 / max(CACurrentMediaTime() - began, 0.001) / cores * 100
        lines.append(String(format: "%@%@ frames=%d missed=%d (%.1f%%) missed_with_row=%d p50_ms=%.1f p95_ms=%.1f p99_ms=%.1f longest_ms=%.0f cpu_ms=%.0f others=%.0f%% front=%@ heat=%d mb=%.0f shown=%d cells_made=%d show_ms=%.0f row_p50_ms=%.1f row_p95_ms=%.1f row_max_ms=%.1f hits=%d misses=%d decode_ms=%.0f texts=%d text_ms=%.0f measured=%d measure_ms=%.0f",
                            pass.name, valid && inFront ? "" : " INVALID", gaps.count, missed, Double(missed) / Double(max(gaps.count + missed, 1)) * 100, withRow,
                            at(0.5, times), at(0.95, times), at(0.99, times), times.last ?? 0, used, others, inFront ? "YES" : "NO", ProcessInfo.processInfo.thermalState.rawValue, Self.megabytes(),
                            c.shown, c.made, c.show, at(0.5, rows), at(0.95, rows), rows.last ?? 0, c.hits, c.misses, c.decode, c.texts, c.text, c.measured, c.measure))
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
