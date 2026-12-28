import CommandSystem
import Testing
@testable import AppUI

/// The composer's input rules without a view.
@MainActor
struct ComposerInputTests {
    private let draft = ComposerDraft()

    private func input(shellHistory: [String] = []) -> ComposerInput {
        let input = ComposerInput()
        input.start(.init(draft: draft, commands: { CommandRegistry() }, commandRows: { _ in [] }, recency: { [:] }, prompts: { _, _ in { [] } },
                          hasProject: { true }, shellHistory: { shellHistory }, animate: { $0() }))
        return input
    }

    /// Like the view, which tells of each change of the text.
    private func change(_ input: ComposerInput, _ work: () -> Void) {
        let before = draft.text
        work()
        if draft.text != before { input.textChanged(draft.text) }
    }

    private func press(_ key: ComposerKey, _ input: ComposerInput) -> ComposerInput.Outcome {
        var outcome = ComposerInput.Outcome.unhandled
        change(input) { outcome = input.handle(key) }
        return outcome
    }

    @Test func whatReachesPastTheComposerIsHandedBack() {
        let input = input()
        #expect(press(.enter, input) == .submit && press(.escape, input) == .leave && press(.shiftTab, input) == .cycleMode)
        #expect(press(.up, input) == .unhandled && press(.tab, input) == .unhandled && press(.backspaceOnEmpty, input) == .unhandled)
        draft.shellMode = true
        #expect(press(.up, input) == .unhandled, "no earlier commands")
        #expect(press(.backspaceOnEmpty, input) == .handled && !draft.shellMode)
    }

    /// ↑ on the oldest command changes nothing; what's typed next still ends browsing, so ↓ doesn't replace it.
    @Test func typingAfterTheOldestCommandIsKept() {
        let input = input(shellHistory: ["old", "new"])
        draft.shellMode = true
        for _ in 0..<3 { #expect(press(.up, input) == .handled) }
        #expect(draft.text == "old")
        change(input) { draft.text = "older" }
        #expect(draft.shellHistoryIndex == nil)
        #expect(press(.down, input) == .unhandled && draft.text == "older")
    }
}
