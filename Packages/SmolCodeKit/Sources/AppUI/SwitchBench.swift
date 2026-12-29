import AppKit
import QuartzCore
import AppCore

/// A debug benchmark of switching Sessions (`-switchBenchPath FILE`). A few seconds after launch it selects the Sessions
/// in `-switchBenchSessions ID,ID,...` in turn, `-switchBenchRounds` times (default 5), the way a click in the sidebar
/// does (`AppModel.select`), one switch every `-switchBenchGap` seconds (default 1.2). Each switch is timed from the
/// selection to the first display frame that shows the new transcript's rows (`shown_ms`); `select_ms` is the select
/// call itself, `rows_ms` until the transcript's outline is read, `hitch_ms` the longest gap between display frames from
/// the selection until 0.5 s after it is shown, and `cpu_ms` the process's CPU time over the whole gap. The first visit
/// of each Session is reported apart (`_cold`): the later ones find the file in the page cache. `wrong` counts the frames
/// that still showed another Session's rows, `blank` those that showed none, or a table without its rows' views yet. With `-switchBenchScroll F` each Session is
/// scrolled to F of its length at its first visit, and `moved_pt` is the furthest what was read then is from its place at a
/// later one (-1: another row). With `-switchBenchMarks YES`, for Sessions whose every prompt and reply holds `mark-<ID's first 8>`
/// (`perf switch` with SWITCH_MARKED=1), the text in the cells on screen is read on every frame: `foreign` counts the frames with
/// another Session's, `read` those where text was there to check. One line per Session and one for all go to FILE; `-switchBenchQuit YES` quits the app after. `scripts/dev/perf switch` runs it.
@MainActor
final class SwitchBench: NSObject {
    private static var started = false
    private let path: String
    private let ids: [SessionID]
    private var rounds = 5
    private var gap = 1.2
    private var link: CADisplayLink?
    private weak var window: NSWindow?

    private struct Sample { var id: SessionID; var cold: Bool; var select = 0.0, rows = -1.0, shown = -1.0, hitch = 0.0, cpu = 0.0, wrong = 0, blank = 0, foreign = 0, read = 0, moved: Double? }
    private var samples: [Sample] = []
    private var current: Sample?
    private var t0 = 0.0, cpu0 = 0.0, lastFrame = 0.0
    private var places: [SessionID: (row: Int, y: CGFloat)] = [:]
    private let marks = UserDefaults.standard.bool(forKey: "switchBenchMarks")
    private let scrollTo = UserDefaults.standard.double(forKey: "switchBenchScroll")
    private var visited: Set<SessionID> = []

    static func startIfAsked() {
        let d = UserDefaults.standard
        guard !started, let path = d.string(forKey: "switchBenchPath") else { return }
        started = true
        let ids = (d.string(forKey: "switchBenchSessions") ?? "").split(separator: ",").map { SessionID(String($0)) }
        let bench = SwitchBench(path: path, ids: ids)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { bench.run() }
    }

    private init(path: String, ids: [SessionID]) {
        self.path = path
        self.ids = ids
        let d = UserDefaults.standard
        if d.integer(forKey: "switchBenchRounds") > 0 { rounds = d.integer(forKey: "switchBenchRounds") }
        if d.double(forKey: "switchBenchGap") > 0 { gap = d.double(forKey: "switchBenchGap") }
    }

    private func run() {
        guard ids.count > 1 else { write("error=needs-two-sessions"); return }
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }), let view = window.contentView else {
            write("error=no-window"); return
        }
        self.window = window
        let link = view.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        // Start on the last one, so the first switch is to the first and every Session is visited cold once.
        AppModel.current?.select(ids.last)
        DispatchQueue.main.asyncAfter(deadline: .now() + gap) { self.step(0) }
    }

    private func step(_ i: Int) {
        if let current { samples.append(current); self.current = nil }
        guard i < rounds * ids.count, let model = AppModel.current else { finish(); return }
        let id = ids[i % ids.count]
        var sample = Sample(id: id, cold: !visited.contains(id))
        visited.insert(id)
        cpu0 = Self.cpuMilliseconds()
        t0 = CACurrentMediaTime()
        lastFrame = t0
        model.select(id)
        sample.select = (CACurrentMediaTime() - t0) * 1000
        current = sample
        if scrollTo > 0, sample.cold {
            DispatchQueue.main.asyncAfter(deadline: .now() + gap * 0.6) {
                guard let table = self.window?.contentView.flatMap(Self.transcript(in:)), let scroll = table.enclosingScrollView else { return }
                scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: max(-scroll.contentInsets.top,
                    min(table.frame.height * self.scrollTo, table.frame.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom))))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + gap) {
            if self.scrollTo > 0, sample.cold { self.places[id] = self.window?.contentView.flatMap(Self.transcript(in:)).map(Self.place) }
            self.current?.cpu = Self.cpuMilliseconds() - self.cpu0
            self.step(i + 1)
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard var s = current else { return }
        let now = CACurrentMediaTime()
        let ms = { (t: Double) in (t - self.t0) * 1000 }
        if s.shown < 0 || ms(now) < s.shown + 500 { s.hitch = max(s.hitch, (now - lastFrame) * 1000) }
        lastFrame = now
        if marks, let table = window?.contentView.flatMap(Self.transcript(in:)) {
            let texts = Self.texts(table), own = "mark-" + s.id.rawValue.prefix(8)
            if !texts.isEmpty { s.read += 1 }
            if texts.contains(where: { !$0.contains(own) }) { s.foreign += 1 }
        }
        if s.shown < 0, let transcript = AppModel.current?.transcript, transcript.sessionID == s.id {
            if s.rows < 0, !transcript.rows.isEmpty { s.rows = ms(now) }
            let table = window?.contentView.flatMap(Self.transcript(in:))
            let shown = (table?.enclosingScrollView as? TranscriptScrollView)?.shown
            if let shown, shown.rows > 0, shown.transcript != ObjectIdentifier(transcript) { s.wrong += 1 } else if (shown?.rows ?? 0) == 0 || table.map(Self.showsCells) != true { s.blank += 1 }
            if s.rows >= 0, let table, let shown, shown.transcript == ObjectIdentifier(transcript), shown.rows == transcript.rows.count,
               Self.showsCells(table) {
                CATransaction.flush()
                s.shown = ms(CACurrentMediaTime())
                if let old = places[s.id] {
                    let new = Self.place(table)
                    s.moved = new.row == old.row ? abs(new.y - old.y) : -1
                }
            }
        }
        current = s
    }

    private func finish() {
        link?.invalidate()
        link = nil
        func mean(_ v: [Double]) -> Double { v.isEmpty ? -1 : v.reduce(0, +) / Double(v.count) }
        func line(_ name: String, _ all: [Sample]) -> String {
            let cold = all.filter(\.cold), warm = all.filter { !$0.cold }
            let shown = warm.map(\.shown).sorted(), moved = warm.compactMap(\.moved)
            return String(format: "%@ switches=%d shown_cold_ms=%.0f shown_ms=%.1f shown_max_ms=%.0f rows_ms=%.1f select_ms=%.2f hitch_cold_ms=%.0f hitch_ms=%.1f hitch_max_ms=%.0f cpu_ms=%.0f missed=%d wrong=%d blank=%.1f moved_pt=%@%@",
                          name, all.count, mean(cold.map(\.shown)), mean(shown), shown.last ?? -1, mean(warm.map(\.rows)),
                          mean(all.map(\.select)), mean(cold.map(\.hitch)), mean(warm.map(\.hitch)),
                          warm.map(\.hitch).max() ?? -1, mean(warm.map(\.cpu)), all.filter { $0.shown < 0 }.count,
                          all.map(\.wrong).reduce(0, +), mean(warm.map { Double($0.blank) }),
                          moved.isEmpty ? "none" : moved.contains(-1) ? "-1" : String(format: "%.1f", moved.max()!),
                          marks ? " foreign=\(all.map(\.foreign).reduce(0, +)) read=\(all.map(\.read).reduce(0, +))" : "")
        }
        var lines = ids.map { id in line(String(id.rawValue.prefix(8)), samples.filter { $0.id == id }) }
        lines.append(line("all", samples))
        write(lines.joined(separator: "\n"))
        if UserDefaults.standard.bool(forKey: "switchBenchQuit") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { AppLifecycleDelegate.quit() }
        }
    }

    /// The transcript's table (a side chat's is shorter), never the sidebar's list, which can be taller than a short transcript.
    static func transcript(in view: NSView) -> NSTableView? {
        var best: NSTableView?
        func visit(_ v: NSView) {
            if let t = v as? NSTableView, t.enclosingScrollView is TranscriptScrollView, t.frame.height > (best?.frame.height ?? 0) { best = t }
            v.subviews.forEach(visit)
        }
        visit(view)
        return best
    }

    /// The first row on screen and how far its top is from the view's.
    private static func place(_ table: NSTableView) -> (row: Int, y: CGFloat) {
        let row = table.rows(in: table.visibleRect).lowerBound
        return (row, table.rect(ofRow: row).minY - table.visibleRect.minY)
    }

    /// The text of the prompts and replies in the visible rows' cells.
    private static func texts(_ table: NSTableView) -> [String] {
        func walk(_ v: NSView) -> [String] { (v as? NSTextView).map { $0.string.isEmpty ? [] : [$0.string] } ?? v.subviews.flatMap(walk) }
        let visible = table.rows(in: table.visibleRect)
        return (visible.lowerBound..<visible.upperBound).flatMap { table.view(atColumn: 0, row: $0, makeIfNecessary: false).map(walk) ?? [] }
    }

    /// Whether the rows in the table's visible part have their views.
    private static func showsCells(_ table: NSTableView) -> Bool {
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0, table.window != nil else { return false }
        return table.view(atColumn: 0, row: visible.location, makeIfNecessary: false) != nil
            && table.view(atColumn: 0, row: visible.location + visible.length - 1, makeIfNecessary: false) != nil
    }

    private func write(_ text: String) {
        FileManager.default.createFile(atPath: path, contents: Data((text + "\n").utf8))
    }

    static func cpuMilliseconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func ms(_ t: timeval) -> Double { Double(t.tv_sec) * 1000 + Double(t.tv_usec) / 1000 }
        return ms(usage.ru_utime) + ms(usage.ru_stime)
    }
}
