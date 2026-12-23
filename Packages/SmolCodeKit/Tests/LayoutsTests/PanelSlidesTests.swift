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

    /// The Layout reads how the row is laid out; only the effects follow the moving value.
    @Test func movingUpdatesOnlyWhatFollowsIt() {
        let slides = PanelSlides()
        slides.begin(0, width: 400, open: true)
        nonisolated(unsafe) var layout = false, effect = false
        withObservationTracking { _ = (slides.distance, slides.overhang, slides.laidOut()) } onChange: { layout = true }
        withObservationTracking { _ = slides.shift() } onChange: { effect = true }
        slides.move(0, to: 1)
        #expect(!layout && effect)
    }

    @Test func effectsStopAtTheEdges() {
        func x(_ shift: CGFloat) -> CGFloat { PanelShift(shift: shift, distance: 400, travel: 400).effectValue(size: .zero).m31 }
        #expect(x(-12) == 0 && x(150) == 150 && x(412) == 400)
        // A centered column moves half as far as the panel's edge.
        let centered: @Sendable (CGFloat) -> CGFloat = { ($0 - 500) / 2 }
        let column = ColumnShift(shift: 400, distance: 400, leading: centered)
        #expect(column.effectValue(size: CGSize(width: 700, height: 1)).m31 == 200)
        // With the sidebar out, the wide panel starts at the window's edge: the column moves the other way.
        let beside = ColumnShift(shift: 300, distance: 300, edge: .leading, leading: centered)
        #expect(beside.effectValue(size: CGSize(width: 700, height: 1)).m31 == -150)
    }

    /// A closing panel's row is laid out without it: things start back where they were and end where they're laid out.
    @Test func closingMovesToTheLayoutWithoutThePanel() {
        let slides = PanelSlides()
        slides.begin(0, width: 400, open: false)
        #expect(slides.laidOut() == 400 && slides.overhang == 0)
        #expect(PanelShift(slides, travel: 400).effectValue(size: .zero).m31 == -400)
        slides.move(0, to: 0)
        #expect(PanelShift(slides, travel: 400).effectValue(size: .zero).m31 == 0)
        // Turned around halfway: laid out with it again, and still at the same place.
        slides.move(0, to: 0.5)
        let before = 400 + PanelShift(slides, travel: 400).effectValue(size: .zero).m31
        slides.begin(0, width: 400, open: true)
        #expect(slides.overhang == 400)
        #expect(PanelShift(slides, travel: 400).effectValue(size: .zero).m31 == before)
    }

    /// The column's leading edge is at one place whichever way the row is laid out, also where the column gets narrower.
    @Test func aColumnStartsAtTheSamePlaceInBothLayouts() {
        let theme = Theme.base
        let leading: @Sendable (CGFloat) -> CGFloat = { AsideRoom.column(in: $0, reserve: 0, theme: theme).x }
        for shift in [CGFloat(0), 130, 600] {
            let opening = ColumnShift(shift: shift, distance: 600, leading: leading).effectValue(size: CGSize(width: 500, height: 1)).m31
            let closing = ColumnShift(shift: shift, distance: 600, laidOut: 600, leading: leading).effectValue(size: CGSize(width: 1100, height: 1)).m31
            #expect(abs(leading(500) + opening - (leading(1100) + closing)) < 0.01)
        }
    }

    @Test func theSpringArrivesBeforeItSettles() {
        let t = Theme.base.spring.arrival
        #expect(t > 0.2 && t < 0.3)
    }
}

/// Panels opened by ID (ADR 0193).
@MainActor struct PanelStateTests {
    @Test func onlyRememberedPanelsAreOpenAgain() throws {
        try withDefaults { defaults in
            let toggles = ToggleState(defaults: defaults, remembering: [.sidePane])
            toggles.sidePane.show(.filesPanel)
            toggles.panel(.debugPanel).open = true
            #expect(defaults.bool(forKey: "sidePaneOpen"))
            let next = ToggleState(defaults: defaults, remembering: [.sidePane])
            #expect(next.panel(.sidePane).open && !next.panel(.debugPanel).open)
        }
    }

    @Test func openingAPanelRedrawsOnlyWhatReadsIt() {
        let toggles = ToggleState()
        nonisolated(unsafe) var changed = false
        withObservationTracking { _ = toggles.panel(.debugPanel).open } onChange: { changed = true }
        toggles.sidePane.show(.filesPanel)
        #expect(!changed)
        toggles.panel(.debugPanel).open = true
        #expect(changed)
    }
}

/// The side pane's tabs (ADR 0194).
@MainActor struct SidePaneStateTests {
    private let toggles = ToggleState()
    private var pane: SidePaneState { toggles.sidePane }

    @Test func aShortcutOpensSwitchesAndCloses() {
        pane.toggle(.filesPanel)
        #expect(pane.isOpen && pane.isShown(.filesPanel) && pane.tabs == [.filesPanel])
        pane.toggle(.sideChat)
        #expect(pane.isShown(.sideChat) && !pane.isShown(.filesPanel) && pane.tabs == [.filesPanel, .sideChat])
        #expect(pane.built == [.filesPanel, .sideChat])  // the hidden one stays as it was
        pane.toggle(.sideChat)
        #expect(!pane.isOpen && !pane.isShown(.sideChat) && pane.tabs == [.filesPanel, .sideChat])
        pane.toggle(.sideChat)
        #expect(pane.isShown(.sideChat) && pane.built == [.sideChat])  // built again only when shown
    }

    @Test func closingTheShownTabShowsItsNeighbour() {
        pane.show(.filesPanel); pane.show(.sideChat); pane.show(.filesPanel)
        pane.close(.filesPanel)
        #expect(pane.isShown(.sideChat) && pane.tabs == [.sideChat] && pane.built == [.sideChat])
    }

    @Test func closingAHiddenTabKeepsTheShownOne() {
        pane.show(.filesPanel); pane.show(.sideChat)
        pane.close(.filesPanel)
        #expect(pane.isShown(.sideChat) && pane.tabs == [.sideChat])
    }

    @Test func closingTheLastTabClosesThePaneAndIsGoneWhenItOpensAgain() {
        pane.show(.filesPanel)
        pane.close(.filesPanel)
        #expect(!pane.isOpen && pane.tabs == [.filesPanel])  // still drawn while the pane slides out
        pane.show(.sideChat)
        #expect(pane.tabs == [.sideChat])
    }

    /// A running shell gets its tab back without being shown (ADR 0197).
    @Test func aKeptTabIsInTheBarWithoutShowing() {
        pane.show(.filesPanel)
        pane.keep(.shellTerminal)
        #expect(pane.isShown(.filesPanel) && pane.tabs == [.filesPanel, .shellTerminal] && pane.built == [.filesPanel])
        pane.close(.filesPanel); pane.close(.shellTerminal)
        pane.keep(.shellTerminal)
        #expect(!pane.isOpen && pane.tabs == [.shellTerminal])
        pane.show(.filesPanel)
        #expect(pane.tabs == [.shellTerminal, .filesPanel])  // no longer the closed last tab, which would go now
    }

    @Test func theToggleOpensThePaneAsItWas() {
        pane.togglePane()
        #expect(pane.isShown(.filesPanel))  // no tabs yet: Files
        pane.show(.sideChat)
        pane.togglePane()
        #expect(!pane.isOpen)
        pane.togglePane()
        #expect(pane.isShown(.sideChat) && pane.tabs == [.filesPanel, .sideChat])
        pane.close(.filesPanel); pane.close(.sideChat)
        pane.togglePane()
        #expect(pane.tabs == [.filesPanel])
    }

    @Test func tabsAreRememberedAndTheirStateIsMarkedRestored() throws {
        try withDefaults { defaults in
            let first = ToggleState(defaults: defaults, remembering: [.sidePane]).sidePane
            #expect(first.tabs.isEmpty && !first.isOpen)
            first.show(.filesPanel); first.show(.sideChat)
            let next = ToggleState(defaults: defaults, remembering: [.sidePane]).sidePane
            #expect(next.isShown(.sideChat) && next.tabs == [.filesPanel, .sideChat] && next.built == [.sideChat])
            #expect(next.restored)
            next.close(.sideChat)
            #expect(!next.restored)
            next.close(.filesPanel)
            let last = ToggleState(defaults: defaults, remembering: [.sidePane]).sidePane
            #expect(!last.isOpen && last.tabs.isEmpty)
        }
    }

    /// Files open from before the pane existed: the pane opens on it.
    @Test func anOpenPaneWithNoRememberedTabsShowsFiles() throws {
        try withDefaults { defaults in
            defaults.set(true, forKey: "sidePaneOpen")
            #expect(ToggleState(defaults: defaults, remembering: [.sidePane]).sidePane.isShown(.filesPanel))
        }
    }

    @Test func switchingTabsRedrawsOnlyWhatReadsThem() {
        pane.show(.filesPanel)
        nonisolated(unsafe) var changed = false
        withObservationTracking { _ = pane.isShown(.debugPanel) } onChange: { changed = true }
        pane.show(.sideChat)
        #expect(!changed)
    }
}

@MainActor private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
    let name = "PanelStateTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    try body(defaults)
}
