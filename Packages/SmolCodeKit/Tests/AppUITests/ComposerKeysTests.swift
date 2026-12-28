import AppCore
import AppKit
import Foundation
import Layouts
import SwiftUI
import TestFixtures
import Testing
@testable import AppUI

/// What the keys do in the composer, layer by layer, on the real view in a window.
@MainActor
struct ComposerKeysTests {
    @MainActor
    private final class Shown {
        let root: URL, model: AppModel, launcher = InMemoryLauncher(), id: SessionID
        private(set) var window: NSWindow!

        /// `floating`: with the floating composer over a maximized Files tab too, open.
        init(floating: Bool = false) throws {
            root = FileManager.default.temporaryDirectory.appending(path: "composer-keys-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            model = try AppModel(paths: AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex")),
                                 inMemoryIndex: true, defaults: MemoryDefaults())
            model.harnesses.claude.launcher = launcher
            id = model.startNewSession(folder: root)
            if floating {
                model.toggles.sidePane.show(.filesPanel)
                model.toggles.sidePane.cover.toggle()
                model.composer.draft.floatingOpen = true
            }
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let view = VStack {
                Spacer()
                if floating { FloatingComposer() }
                ComposerView()
            }
            window.contentView = NSHostingView(rootView: view.frame(width: 900, height: 700).environment(model).environment(\.theme, Theme.default))
            window.orderFrontRegardless()
            window.layoutIfNeeded()
        }

        /// The composers' text views, top to bottom: the floating one first.
        var fields: [SubmittingTextView] {
            func walk(_ view: NSView) -> [SubmittingTextView] { (view as? SubmittingTextView).map { [$0] } ?? view.subviews.flatMap(walk) }
            return walk(window.contentView!).sorted { $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY }
        }

        var draft: ComposerDraft { model.composer.draft }

        func settle() async throws {
            for _ in 0..<3 {
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        func type(_ text: String, in field: Int = 0) async throws {
            let view = try #require(fields.indices.contains(field) ? fields[field] : nil)
            view.insertText(text, replacementRange: view.selectedRange())
            try await settle()
        }

        func press(_ key: Key, in field: Int = 0) async throws {
            let view = try #require(fields.indices.contains(field) ? fields[field] : nil)
            view.keyDown(with: try event(key))
            try await settle()
        }

        /// ⌘↩, which is the send button's.
        func pressCommandReturn() async throws {
            _ = window.performKeyEquivalent(with: try event(.commandReturn))
            try await settle()
        }

        func event(_ key: Key) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: key.modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                          context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: false,
                                          keyCode: key.code))
        }

        func written(_ text: String) -> Bool { launcher.connection.written.contains { $0.contains(text) } }

        /// Waits for what a key started in a task.
        func eventually(_ condition: () -> Bool) async throws -> Bool {
            for _ in 0..<100 {
                if condition() { return true }
                try await Task.sleep(for: .milliseconds(20))
            }
            return false
        }

        func close() async {
            window.close()
            await model.services.pool.shutdownAll()
            try? FileManager.default.removeItem(at: root)
        }
    }

    private enum Key {
        case enter, commandReturn, tab, escape, up, down, backspace, history

        var code: UInt16 {
            switch self {
            case .enter, .commandReturn: 36
            case .tab: 48
            case .escape: 53
            case .up: 126
            case .down: 125
            case .backspace: 51
            case .history: 15
            }
        }
        var modifiers: NSEvent.ModifierFlags {
            switch self {
            case .commandReturn: .command
            case .history: .control
            default: []
            }
        }
        var characters: String {
            switch self {
            case .enter, .commandReturn: "\r"
            case .tab: "\t"
            case .escape: "\u{1B}"
            case .up: "\u{F700}"
            case .down: "\u{F701}"
            case .backspace: "\u{7F}"
            case .history: "r"
            }
        }
    }

    private func with(floating: Bool = false, _ body: (Shown) async throws -> Void) async throws {
        let shown = try Shown(floating: floating)
        do { try await shown.settle(); try await body(shown) } catch { await shown.close(); throw error }
        await shown.close()
    }

    @Test func returnSendsWhatsTyped() async throws {
        try await with { c in
            try await c.press(.enter)
            #expect(c.launcher.connection.written.isEmpty, "nothing to send")
            try await c.type("Hello there")
            #expect(c.draft.text == "Hello there")
            try await c.press(.enter)
            #expect(c.draft.text.isEmpty && c.fields[0].string.isEmpty)
            #expect(try await c.eventually { c.written("Hello there") })
        }
    }

    /// Comments, images and command output go by themselves; a quote needs a message.
    @Test func anEmptyFieldSendsOnlyWhatCanGoAlone() async throws {
        try await with { c in
            c.model.composer.quote("a reply", for: c.id)
            try await c.press(.enter)
            try await c.pressCommandReturn()
            #expect(c.model.composer.quotes(of: c.id) == ["a reply"])
            c.model.composer.addComment(path: "a.swift", lines: 1...1, code: "x", text: "why this", for: c.id)
            try await c.settle()
            try await c.pressCommandReturn()
            #expect(try await c.eventually { c.written("why this") && c.written("a reply") })
            #expect(c.model.composer.comments(of: c.id).isEmpty && c.model.composer.quotes(of: c.id).isEmpty)
        }
    }

    /// `/`: the arrows move in the Picker, Tab or Return takes the command as a Chip, and Backspace makes it text again, with the
    /// Picker staying closed until the text no longer starts with `/`.
    @Test func thePickerTakesTheKeysWhileItsOpen() async throws {
        try await with { c in
            try await c.type("/compact")
            try await c.press(.tab)
            #expect(c.draft.chip?.name == "compact" && c.draft.text.isEmpty)
            try await c.press(.backspace)
            #expect(c.draft.chip == nil && c.draft.text == "/compact" && c.draft.pickerDismissed)

            c.draft.text = ""
            try await c.settle()
            #expect(!c.draft.pickerDismissed)
            try await c.type("/c")
            try await c.press(.enter)
            let first = c.draft.chip?.name
            try await c.press(.backspace)
            c.draft.text = ""
            try await c.settle()
            try await c.type("/c")
            try await c.press(.down)
            try await c.press(.enter)
            #expect(first != nil && c.draft.chip != nil && c.draft.chip?.name != first)
            #expect(c.launcher.connection.written.isEmpty, "choosing sends nothing")
        }
    }

    /// Esc closes the Picker first; then it's Return's text again.
    @Test func escapeClosesThePickerFirst() async throws {
        try await with { c in
            c.model.workspaces.showSwitcher = true
            try await c.type("/comp")
            try await c.press(.escape)
            #expect(c.draft.pickerDismissed && c.draft.text == "/comp" && c.model.workspaces.showSwitcher)
            try await c.press(.escape)
            #expect(!c.model.workspaces.showSwitcher)
            try await c.type("act")
            try await c.press(.tab)
            #expect(c.draft.chip == nil, "dismissed until the text stops starting with /")
        }
    }

    @Test func escapeStopsTheTurn() async throws {
        try await with { c in
            try await c.type("Hello")
            try await c.press(.enter)
            #expect(try await c.eventually { c.model.runtime(for: c.id)?.isTurnActive == true && c.written("Hello") })
            try await c.press(.escape)
            #expect(try await c.eventually { c.written("interrupt") })
        }
    }

    /// `!` turns shell mode on and stays on for the next command; ↑ and ↓ go through the earlier ones; Backspace leaves.
    @Test func shellModeRunsAndRemembers() async throws {
        try await with { c in
            try await c.type("!true 1")
            #expect(c.draft.shellMode && c.draft.text == "true 1")
            try await c.press(.enter)
            #expect(c.draft.shellMode && c.draft.text.isEmpty)
            try await c.type("true 2")
            try await c.press(.enter)
            #expect(c.model.shellCommands.commands(of: c.id).map(\.command) == ["true 1", "true 2"])

            try await c.press(.up)
            #expect(c.draft.text == "true 2")
            try await c.press(.up)
            #expect(c.draft.text == "true 1")
            try await c.press(.up)
            #expect(c.draft.text == "true 1", "the oldest")
            try await c.press(.down)
            #expect(c.draft.text == "true 2")
            try await c.press(.down)
            #expect(c.draft.text.isEmpty)
            try await c.press(.up)
            try await c.type("0")
            #expect(c.draft.text == "true 20" && c.draft.shellHistoryIndex == nil, "typing ends browsing")
            try await c.press(.up)
            #expect(c.draft.text == "true 20")
            c.draft.text = ""
            try await c.settle()
            try await c.press(.backspace)
            #expect(!c.draft.shellMode)
            #expect(c.launcher.connection.written.isEmpty)
        }
    }

    /// ⌃R opens prompt history, whose field takes the keyboard; Esc there gives it back to the composer.
    @Test func promptHistoryGivesTheKeyboardBack() async throws {
        try await with { c in
            try await c.type("kept")
            try await c.press(.history)
            func searchField(_ view: NSView) -> NSTextField? {
                (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(searchField).first
            }
            #expect(searchField(c.window.contentView!) != nil)
            c.window.makeFirstResponder(try #require(searchField(c.window.contentView!)))
            c.window.sendEvent(try c.event(.escape))
            try await c.settle()
            #expect(searchField(c.window.contentView!) == nil)
            #expect(c.window.firstResponder === c.fields[0])
            #expect(c.draft.text == "kept")
        }
    }

    /// Two composers show one draft; only the one in use acts on it, and the floating one closes once it has sent.
    @Test func theFloatingComposerClosesAfterSending() async throws {
        try await with(floating: true) { c in
            try #require(c.fields.count == 2)
            try await c.type("!!x")
            #expect(c.draft.shellMode && c.draft.text == "!x", "one ! taken, not one by each")
            c.draft.text = ""
            c.draft.shellMode = false
            try await c.settle()
            try await c.type("From the file")
            #expect(c.fields[1].string == "From the file")
            try await c.press(.enter)
            #expect(!c.draft.floatingOpen && c.draft.text.isEmpty)
            #expect(try await c.eventually { c.written("From the file") })
        }
    }

    /// Esc in the floating composer closes it, with what's typed kept, and doesn't stop the turn.
    @Test func escapeClosesTheFloatingComposer() async throws {
        try await with(floating: true) { c in
            try await c.type("half a thought")
            try await c.press(.escape)
            #expect(!c.draft.floatingOpen && c.draft.text == "half a thought")
        }
    }
}
