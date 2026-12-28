import AppKit
import Layouts
import SwiftUI
import XCTest
@testable import AppUI

/// The code view with a long diff: opening it, scrolling through it and changing its width. On request only, in Release, for
/// two commits in turn in the same sitting (one run varies too much with what else the machine does):
///
///     CODE_VIEW_BENCHMARK=1 swift test -c release -Xswiftc -enable-testing --filter CodeViewBenchmarks
@MainActor
final class CodeViewBenchmarks: XCTestCase {
    @Observable final class Shown { var width: CGFloat = 700 }

    private struct Host: View {
        let shown: Shown, text: String, diff: LineChanges
        var body: some View {
            CodeTextView(id: "a.txt", version: 1, text: text, spans: nil,
                         cards: [LineCard(id: "c", line: 20, view: AnyView(Color.red.frame(height: 60)))], onAddComment: { _ in }, diff: diff)
                .frame(width: shown.width, height: 800)
                .frame(width: 1000, alignment: .leading)
        }
    }

    func testLongDiff() throws {
        guard ProcessInfo.processInfo.environment["CODE_VIEW_BENCHMARK"] != nil else { throw XCTSkip("CODE_VIEW_BENCHMARK=1 to run") }
        let long = String(repeating: "word ", count: 24)
        let text = (0..<8000).map { $0 % 5 == 0 ? "\($0) \(long)\n" : "\($0) let value = make(\($0))\n" }.joined()
        var diff = LineChanges()
        for line in stride(from: 0, to: 8000, by: 6) {
            diff.removed[line] = ["\(line) old \(long)", "one more"]
            diff.added.insert(line)
        }
        _ = try run(text, diff)  // fonts, symbols and the frameworks' first use
        var opens: [Double] = [], scrolls: [Double] = [], widths: [Double] = []
        for _ in 0..<5 {
            let (open, scroll, width) = try run(text, diff)
            opens.append(open); scrolls.append(scroll); widths.append(width)
        }
        func line(_ xs: [Double]) -> String { let s = xs.sorted(); return String(format: "%.1f (%.1f–%.1f)", s[2], s[0], s[4]) }
        print("CODE VIEW BENCHMARK cpu ms, median (range): open \(line(opens)) | scroll 300 steps \(line(scrolls)) | 24 widths \(line(widths))")
    }

    private func run(_ text: String, _ diff: LineChanges) throws -> (Double, Double, Double) {
        let shown = Shown()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func draw() {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
        }
        let open = cpu {
            window.contentView = NSHostingView(rootView: Host(shown: shown, text: text, diff: diff))
            window.orderFrontRegardless()
            for _ in 0..<5 { draw() }
        }
        func find(_ view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(find).first }
        let scroll = try XCTUnwrap(find(window.contentView!))
        let scrolling = cpu {
            for step in 1...300 {
                scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: CGFloat(step) * 90))
                scroll.reflectScrolledClipView(scroll.contentView)
                draw()
            }
        }
        let widths = cpu {
            for step in 1...24 {
                shown.width = 700 - CGFloat(step <= 12 ? step : 24 - step) * 20
                draw()
            }
        }
        return (open, scrolling, widths)
    }

    private func cpu(_ work: () -> Void) -> Double {
        let start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        work()
        return Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start) / 1e6
    }
}
