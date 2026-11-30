import AppKit
import Diagnostics
import Foundation
import Layouts
import SwiftUI
import XCTest
@testable import AppUI

/// SwiftUI vs AppKit reply text (ADR 0082), measured the way the transcript uses them. On request only:
///
///     REPLY_BENCHMARK=1 swift test --filter ReplyRendererBenchmarks
///
/// Each renderer runs `runs` times, each run in a fresh child process (memory isn't shared between them), over
/// `count` replies built like `scripts/make-fixtures --markdown`. Phases, per run:
/// - **measure cold / warm**: every reply's height at the readable width through a sizer `NSHostingView`, as
///   `TranscriptView.heightOfRow` does; cold is the first pass (caches empty), warm the median of 5 more.
/// - **render**: each reply in its own `NSHostingView`, laid out and drawn into a bitmap (time), all kept alive;
///   memory is the settled footprint over the baseline, per reply.
/// - **stream**: one reply growing in `steps` updates (parse, measure, lay out, draw), as while it streams in.
@MainActor
final class ReplyRendererBenchmarks: XCTestCase {
    static let count = 60
    static let runs = 3
    static let steps = 150
    static let width: CGFloat = 680 + 48

    func testCompareRenderers() throws {
        guard ProcessInfo.processInfo.environment["REPLY_BENCHMARK"] != nil else { throw XCTSkip("REPLY_BENCHMARK=1 to run") }
        var table: [String: [String: [Double]]] = [:]
        for renderer in ["swiftUI", "appKit"] {
            for _ in 0..<Self.runs {
                for (k, v) in try child(renderer) { table[renderer, default: [:]][k, default: []].append(v) }
            }
        }
        let keys = ["measureColdMs", "measureWarmMs", "renderMs", "perReplyKB", "renderedMB", "streamStepMedianMs", "streamStepP95Ms", "peakMB"]
        var lines = ["REPLY BENCHMARK (\(Self.count) replies, \(Self.runs) runs each, median of runs)",
                     String(format: "%-20@ %12@ %12@ %10@", "metric" as NSString, "swiftUI" as NSString, "appKit" as NSString, "change" as NSString)]
        for k in keys {
            let a = median(table["swiftUI"]?[k] ?? []), b = median(table["appKit"]?[k] ?? [])
            lines.append(String(format: "%-20@ %12.2f %12.2f %+9.0f%%", k as NSString, a, b, a == 0 ? 0 : (b - a) / a * 100))
        }
        print(lines.joined(separator: "\n"))
        if let out = ProcessInfo.processInfo.environment["REPLY_BENCHMARK_OUT"] {
            try JSONSerialization.data(withJSONObject: table, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: out))
        }
    }

    private func median(_ xs: [Double]) -> Double {
        let s = xs.sorted()
        return s.isEmpty ? .nan : s[s.count / 2]
    }

    private func child(_ renderer: String) throws -> [String: Double] {
        let out = FileManager.default.temporaryDirectory.appending(path: "reply-bench-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        var env = ProcessInfo.processInfo.environment
        env["REPLY_BENCH_CHILD"] = renderer
        env["REPLY_BENCH_OUT"] = out.path
        let p = Process()
        p.executableURL = try XCTUnwrap(Bundle.main.executableURL)
        p.arguments = ["-XCTest", "MemoryTests.ReplyRendererBenchmarks/testChild", Bundle(for: Self.self).bundlePath]
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "child \(renderer)")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: out)) as? [String: Double])
    }

    // MARK: Child

    func testChild() throws {
        let env = ProcessInfo.processInfo.environment
        guard let name = env["REPLY_BENCH_CHILD"], let out = env["REPLY_BENCH_OUT"] else { throw XCTSkip("child of testCompareRenderers") }
        let appKit = name == "appKit"
        let theme = Theme.default
        func view(_ blocks: [MarkdownBlock]) -> AnyView {
            AnyView(Group {
                if appKit { ReplyTextView(blocks: blocks) } else { MarkdownView(blocks: blocks) }
            }.readableColumn(theme))
        }
        let replies = (0..<Self.count).map { MarkdownBlocks.parse(BenchmarkMarkdown.reply($0)) }
        var result: [String: Double] = [:]
        let baseline = settledMB()

        // Measure: the transcript's sizer path.
        let sizer = NSHostingController(rootView: AnyView(EmptyView()))  // as TranscriptView measures rows
        func measureAll() -> Double {
            let start = ContinuousClock.now
            for blocks in replies {
                sizer.rootView = view(blocks)
                _ = sizer.sizeThatFits(in: CGSize(width: Self.width, height: .greatestFiniteMagnitude))
            }
            return ms(ContinuousClock.now - start)
        }
        result["measureColdMs"] = measureAll()
        result["measureWarmMs"] = (0..<5).map { _ in measureAll() }.sorted()[2]

        // Render: one hosting view per reply, laid out and drawn, all alive.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 800), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        let before = settledMB()
        var hosts: [NSView] = []
        var renderTime = Duration.zero
        for blocks in replies {
            let start = ContinuousClock.now
            let host = NSHostingView(rootView: view(blocks))
            let size = host.fittingSize
            host.frame = NSRect(x: 0, y: 0, width: Self.width, height: max(size.height, 1))
            window.contentView?.addSubview(host)
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) { host.cacheDisplay(in: host.bounds, to: rep) }
            renderTime += ContinuousClock.now - start
            hosts.append(host)
        }
        result["renderMs"] = ms(renderTime)
        let rendered = settledMB()
        result["renderedMB"] = rendered - before
        result["perReplyKB"] = (rendered - before) * 1024 / Double(Self.count)

        // Stream: a long reply arriving in `steps` pieces.
        let full = (0..<4).map { BenchmarkMarkdown.reply($0) }.joined(separator: "\n\n")
        let streamHost = NSHostingView(rootView: AnyView(EmptyView()))
        window.contentView?.addSubview(streamHost)
        var steps: [Double] = []
        for i in 1...Self.steps {
            let prefix = String(full.prefix(full.count * i / Self.steps))
            let start = ContinuousClock.now
            let v = view(MarkdownBlocks.parse(prefix))
            sizer.rootView = v
            let h = sizer.sizeThatFits(in: CGSize(width: Self.width, height: .greatestFiniteMagnitude)).height
            streamHost.rootView = v
            streamHost.frame = NSRect(x: 0, y: 0, width: Self.width, height: max(h, 1))
            streamHost.layoutSubtreeIfNeeded()
            if let rep = streamHost.bitmapImageRepForCachingDisplay(in: streamHost.bounds) { streamHost.cacheDisplay(in: streamHost.bounds, to: rep) }
            steps.append(ms(ContinuousClock.now - start))
        }
        let sorted = steps.sorted()
        result["streamStepMedianMs"] = sorted[sorted.count / 2]
        result["streamStepP95Ms"] = sorted[Int(Double(sorted.count) * 0.95)]
        result["peakMB"] = MemoryFootprint.megabytes(MemoryFootprint.peak() ?? 0) - baseline
        withExtendedLifetime((hosts, window, streamHost)) {}
        try JSONSerialization.data(withJSONObject: result).write(to: URL(fileURLWithPath: out))
    }

    private func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }

    private func settledMB() -> Double {
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        return MemoryFootprint.megabytes(MemoryFootprint.settled() ?? 0)
    }
}

/// The replies of `scripts/make-fixtures --markdown`, in Swift (same blocks and shape).
enum BenchmarkMarkdown {
    static let words = ["cache", "session", "reply", "layout", "selection", "token", "render", "height", "column", "stream"]

    static func sentence(_ n: Int, _ k: Int) -> String {
        let s = (0..<n).map { words[(k + $0) % words.count] }.joined(separator: " ")
        return s.prefix(1).uppercased() + s.dropFirst() + "."
    }

    static func reply(_ i: Int) -> String {
        var parts = ["## Step \(i + 1): what changed", "",
                     "\(sentence(14, i)) The fix lives in `ReplyText.swift` and **keeps** the *existing* look. "
                         + "See the [design notes](https://example.com/notes/\(i)) for \(sentence(9, i + 3).lowercased())", "",
                     "- **First point**: " + sentence(18, i + 1),
                     "- Second point with `inline_code()` and a longer tail. " + sentence(22, i + 2),
                     "  - Nested detail: " + sentence(10, i + 4),
                     "- Third point. " + sentence(8, i + 5), ""]
        if i % 2 == 0 {
            parts += ["```swift", "struct Reply {", "    let blocks: [MarkdownBlock]",
                      "    func height(at width: CGFloat) -> CGFloat { // step \(i)",
                      "        ReplyTextCache.height(document, width: width)", "    }", "}", "```", ""]
        }
        if i % 3 == 0 {
            parts += ["| File | Change | Lines |", "|---|---|---|", "| `ReplyText.swift` | new renderer | 420 |",
                      "| `TranscriptRowView.swift` | switch | 4 |", "| `MarkdownBlocks.swift` | Hashable | \(i + 1) |", ""]
        }
        if i % 4 == 1 { parts += ["> " + sentence(16, i + 6), "", "---", ""] }
        parts += ["1. Ordered one. " + sentence(12, i + 7), "2. Ordered two.", "", sentence(20, i + 8) + " " + sentence(11, i + 9)]
        return parts.joined(separator: "\n")
    }
}
