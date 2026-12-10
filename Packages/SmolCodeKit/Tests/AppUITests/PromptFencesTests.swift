import Testing
@testable import AppUI

struct PromptFencesTests {
    @Test func fencedCodeSplitsOut() {
        let text = "and you can remove that comment\n\n```\n// a\n        // b\n```\n\nit does not bring any value."
        #expect(PromptFences.split(text) == [.text("and you can remove that comment"), .code("// a\n        // b"),
                                             .text("it does not bring any value.")])
        #expect(PromptFences.split("plain") == [.text("plain")])
        #expect(PromptFences.split("x\n```swift\nlet a = 1") == [.text("x"), .code("let a = 1")])
    }
}
