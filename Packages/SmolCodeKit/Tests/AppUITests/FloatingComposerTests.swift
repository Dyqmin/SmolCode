import AppCore
import AppKit
import Foundation
import SwiftUI
import TestFixtures
import Testing
@testable import AppUI

/// The composer over a maximized side pane (ADR 0200).
@MainActor
struct FloatingComposerTests {
    @Test func aDraftIsSummedUpOnOneLine() {
        let draft = ComposerDraft()
        #expect(draft.summary == nil)
        draft.text = "  \n"
        #expect(draft.summary == nil)
        draft.text = "look at\nthis "
        #expect(draft.summary == "look at this")
        draft.shellMode = true
        #expect(draft.summary == "! look at this")
    }

    @Test func itFloatsOnlyOverAMaximizedTabWithoutAFieldOfItsOwn() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "floating-composer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        let model = try AppModel(paths: AppPaths(claudeProjects: Fixtures.claudeHome.appending(path: "projects"), support: support),
                                 inMemoryIndex: true, defaults: MemoryDefaults())
        await model.indexInBackground()
        model.select(SessionID(Fixtures.manifest.sessions["basic"]!))
        let pane = model.toggles.sidePane
        pane.show(.filesPanel)
        #expect(!model.composerFloats)
        pane.cover.toggle()
        #expect(model.composerFloats)
        pane.show(.sideChat)
        #expect(!model.composerFloats)
        pane.show(.changes)
        #expect(model.composerFloats)
        pane.closePane()
        #expect(!model.composerFloats)
    }

    @Test func aClickOutsideTheRegionIsNoticed() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let region = ClickRegion()
        let host = NSHostingView(rootView: Color.clear.frame(width: 50, height: 50)
            .background { ClickRegion.Marker(region: region) }
            .offset(y: -60)
            .frame(width: 200, height: 200, alignment: .bottom))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let click = { (x: CGFloat, y: CGFloat) in
            region.isOutside(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        #expect(!click(100, 85))  // moved up by the offset, as the Picker is
        #expect(click(100, 20))
        #expect(click(10, 85))
    }
}
