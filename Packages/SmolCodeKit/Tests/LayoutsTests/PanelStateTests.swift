import SwiftUI
import Testing
@testable import Layouts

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
