import AppCore
import AppKit
import Layouts
import SwiftUI
import XCTest
@testable import AppUI

/// Typing in the composer: a message, and `/` queries that filter the Picker. On request only, in Release, for two commits in turn in
/// the same sitting:
///
///     COMPOSER_BENCHMARK=1 swift test -c release -Xswiftc -enable-testing --filter ComposerBenchmarks
@MainActor
final class ComposerBenchmarks: XCTestCase {
    func testTyping() throws {
        guard ProcessInfo.processInfo.environment["COMPOSER_BENCHMARK"] != nil else { throw XCTSkip("COMPOSER_BENCHMARK=1 to run") }
        let root = FileManager.default.temporaryDirectory.appending(path: "composer-bench-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "composer-bench-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = try AppModel(paths: AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex")),
                                 inMemoryIndex: true, defaults: defaults)
        _ = model.startNewSession(folder: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: VStack { Spacer(); ComposerView() }.frame(width: 900, height: 700)
            .environment(model).environment(\.theme, Theme.default))
        window.orderFrontRegardless()
        func draw() {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
        }
        for _ in 0..<10 { draw() }
        func find(_ view: NSView) -> SubmittingTextView? { view as? SubmittingTextView ?? view.subviews.lazy.compactMap(find).first }
        let field = try XCTUnwrap(find(window.contentView!))
        func type(_ text: String) {
            for c in text {
                field.insertText(String(c), replacementRange: field.selectedRange())
                draw()
            }
        }
        func clear() {
            model.composer.draft.text = ""
            for _ in 0..<3 { draw() }
        }
        let message = String(repeating: "Look at the composer and say what it does. ", count: 7)
        var messages: [Double] = [], queries: [Double] = []
        for run in 0..<6 {
            let m = cpu { type(message) }
            clear()
            let q = cpu { for _ in 0..<8 { type("/compact"); clear() } }
            if run > 0 { messages.append(m); queries.append(q) }  // the first warms up
        }
        XCTAssertEqual(model.composer.draft.text, "")
        func line(_ xs: [Double]) -> String { let s = xs.sorted(); return String(format: "%.1f (%.1f–%.1f)", s[2], s[0], s[4]) }
        print("COMPOSER BENCHMARK cpu ms, median (range): \(message.count) characters \(line(messages)) | 8 / queries \(line(queries))")
    }

    private func cpu(_ work: () -> Void) -> Double {
        let start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        work()
        return Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start) / 1e6
    }
}
