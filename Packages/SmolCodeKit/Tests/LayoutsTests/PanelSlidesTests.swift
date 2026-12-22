import SwiftUI
import Testing
@testable import Layouts

/// Panels sliding beside the Session (ADR 0191).
@MainActor struct PanelSlidesTests {
    @Test func aPanelMovesWithTheOnesAfterIt() {
        let slides = PanelSlides()
        slides.begin(1, width: 400, open: true)
        #expect(slides.distance == 400)
        #expect(slides.shift(from: 0) == 400 && slides.shift(from: 1) == 400)
        slides.begin(0, width: 600, open: false)  // Files closing meanwhile
        slides.move(1, to: 0.5)
        #expect(slides.shift(from: 0) == 200 && slides.shift(from: 1) == 200)
        slides.move(0, to: 0)
        #expect(slides.shift(from: 0) == 800 && slides.shift(from: 1) == 200)
        slides.end(0); slides.end(1)
        #expect(slides.shift() == 0 && slides.distance == 0)
    }

    @Test func turningAroundKeepsThePlaceAndTheMeasuredWidth() {
        let slides = PanelSlides()
        slides.begin(0, width: 600, open: true)
        slides.measured(0, width: 480)  // the row had less room
        slides.move(0, to: 1)
        slides.begin(0, width: 600, open: false)
        #expect(slides.distance == 480 && slides.shift() == 0)
    }

    @Test func effectsStopAtTheEdges() {
        func x(_ shift: CGFloat) -> CGFloat { PanelShift(shift: shift, distance: 400, travel: 400).effectValue(size: .zero).m31 }
        #expect(x(-12) == 0 && x(150) == 150 && x(412) == 400)
        // A centered column moves half as far as the panel's edge.
        let column = ColumnShift(shift: 400, distance: 400) { _ in 0 }
        #expect(column.effectValue(size: CGSize(width: 700, height: 1)).m31 == 200)
        // With the sidebar out, the wide panel starts at the window's edge: the column's center moves the other way.
        let beside = ColumnShift(shift: 300, distance: 300, edge: .leading) { _ in 0 }
        #expect(beside.effectValue(size: CGSize(width: 700, height: 1)).m31 == -150)
    }

    @Test func theSpringArrivesBeforeItSettles() {
        let t = Theme.base.spring.arrival
        #expect(t > 0.2 && t < 0.3)
    }
}

/// Panels opened by ID (ADR 0193).
@MainActor struct PanelStateTests {
    @Test func onlyRememberedPanelsAreOpenAgain() throws {
        let name = "PanelStateTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let toggles = ToggleState(defaults: defaults, remembering: [.filesPanel])
        #expect(!toggles.panel(.filesPanel).open)
        toggles.panel(.filesPanel).open = true
        toggles.panel(.sideChat).open = true
        #expect(defaults.bool(forKey: "filesPanelOpen"))  // the key from before panels had IDs
        let next = ToggleState(defaults: defaults, remembering: [.filesPanel])
        #expect(next.panel(.filesPanel).open && !next.panel(.sideChat).open)
    }

    @Test func openingAPanelRedrawsOnlyWhatReadsIt() {
        let toggles = ToggleState()
        nonisolated(unsafe) var changed = false
        withObservationTracking { _ = toggles.panel(.sideChat).open } onChange: { changed = true }
        toggles.panel(.filesPanel).open = true
        #expect(!changed)
        toggles.panel(.sideChat).open = true
        #expect(changed)
    }
}
