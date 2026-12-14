import AppKit
import SwiftUI
import Testing
@testable import AppUI

/// The pulsing dots (`LayerDots`) and a running step's shine (`LayerShine`) run on Core Animation: a looping
/// animation on a layer, set against one clock, so the app does nothing per frame and loops in the same state
/// stay in step.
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
            LayerShine(color: .primary).frame(width: 60, height: 20)
        }.frame(width: 200, height: 100))
        window.orderFrontRegardless()
        defer { window.close() }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        func dots(in view: NSView) -> [LayerDotsView] {
            (view as? LayerDotsView).map { [$0] } ?? view.subviews.flatMap(dots)
        }
        let views = dots(in: try #require(window.contentView))
        #expect(views.count == 3)  // the still green dot is a plain shape
        let pulses = views.map { view in (view.layer?.sublayers ?? []).compactMap { $0.animation(forKey: "pulse") } }
        #expect(pulses.map(\.count) == [1, 1, 1])
        // Cycles start on whole periods of the same clock: the two "needs you" dots are in step.
        let a = try #require(pulses[0].first), b = try #require(pulses[1].first)
        #expect(abs(a.beginTime.truncatingRemainder(dividingBy: 1) - b.beginTime.truncatingRemainder(dividingBy: 1)) < 0.01)
        // The shine sweeps on its gradient layer, forever.
        func shines(in view: NSView) -> [LayerShineView] {
            (view as? LayerShineView).map { [$0] } ?? view.subviews.flatMap(shines)
        }
        let content = try #require(window.contentView)
        let shine = try #require(shines(in: content).first)
        let sweep = try #require(shine.layer?.sublayers?.first?.animation(forKey: "shine"))
        #expect(sweep.repeatCount == .infinity)
    }
}
