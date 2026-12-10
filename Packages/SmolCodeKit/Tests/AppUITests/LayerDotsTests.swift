import AppKit
import SwiftUI
import Testing
@testable import AppUI

/// The pulsing dots run on Core Animation (`LayerDots`): a looping animation on each dot's layer, set against one
/// clock, so the app does nothing per frame and dots in the same state pulse together.
struct LayerDotsTests {
    @MainActor @Test func dotsPulseInStepOnCoreAnimation() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: HStack {
            AttentionDot(state: .needsYou)
            AttentionDot(state: .needsYou)
            AttentionDot(state: .working)
            AttentionDot(state: .doneUnreviewed)
            WorkingDots().frame(width: 20, height: 20)
        }.frame(width: 200, height: 100))
        window.orderFrontRegardless()
        defer { window.close() }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        func dots(in view: NSView) -> [LayerDotsView] {
            (view as? LayerDotsView).map { [$0] } ?? view.subviews.flatMap(dots)
        }
        let views = dots(in: try #require(window.contentView))
        #expect(views.count == 4)  // the still green dot is a plain shape
        let pulses = views.map { view in (view.layer?.sublayers ?? []).compactMap { $0.animation(forKey: "pulse") } }
        #expect(pulses.map(\.count) == [1, 1, 1, 4])
        // Cycles start on whole periods of the same clock: the two "needs you" dots are in step.
        let a = try #require(pulses[0].first), b = try #require(pulses[1].first)
        #expect(abs(a.beginTime.truncatingRemainder(dividingBy: 1) - b.beginTime.truncatingRemainder(dividingBy: 1)) < 0.01)
        // The working dots light up a quarter of a second apart.
        let working = pulses[3].map(\.beginTime)
        let gaps = zip(working, working.dropFirst()).map { ($1 - $0).truncatingRemainder(dividingBy: 1) }
        #expect(gaps.allSatisfy { abs(abs($0) - 0.25) < 0.01 || abs(abs($0) - 0.75) < 0.01 })
    }
}
