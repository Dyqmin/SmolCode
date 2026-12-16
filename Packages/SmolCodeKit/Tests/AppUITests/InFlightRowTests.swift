import Testing
@testable import AppUI

/// A streaming reply is split into the rows its JSONL lines will make, so the swap to them changes nothing on screen.
@MainActor
struct InFlightRowTests {
    private func kinds(_ blocks: [InFlightMessage.Block]) -> [String] {
        InFlightRowView.parts(Array(blocks.enumerated().map { (index: $0.offset, block: $0.element) })).map {
            switch $0 {
            case .text(let text): "text:\(text)"
            case .run(let run): "run:" + run.map(\.kind).joined(separator: ",")
            }
        }
    }

    /// Thinking with no text (the CLI's default display, cli-facts.md) gets no step from its JSONL line, so it shows
    /// none while it streams either: its "Thinking" run made the transcript 36 pt shorter at the swap.
    @Test func thinkingWithoutTextMakesNoRun() {
        #expect(kinds([.init(kind: "thinking"), .init(kind: "text", text: "Hello")]) == ["text:Hello"])
        #expect(kinds([.init(kind: "thinking")]).isEmpty)
        #expect(kinds([.init(kind: "thinking"), .init(kind: "tool_use", tool: "Bash")]) == ["run:tool_use"])
    }

    @Test func thinkingWithTextIsARun() {
        #expect(kinds([.init(kind: "thinking", text: "Summary"), .init(kind: "text", text: "Hello")])
                == ["run:thinking", "text:Hello"])
    }
}
