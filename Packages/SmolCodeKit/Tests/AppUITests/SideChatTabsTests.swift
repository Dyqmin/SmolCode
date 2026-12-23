import AppCore
import Testing
@testable import AppUI

/// A Session's side chat tabs in the side pane (ADR 0194).
struct SideChatTabsTests {
    private let a = SessionID("a"), b = SessionID("b")

    @Test func withoutSideChatsThereIsANewOne() {
        let t = SideChatTabs()
        #expect(t.tabs.isEmpty && t.active == nil && t.showsNew)
    }

    @Test func aNewOneKeepsItsTabUntilItsAsked() {
        var t = SideChatTabs()
        t.open(a, title: "all good?")
        #expect(t.active == a && !t.showsNew)
        t.new()
        #expect(t.active == nil && t.showsNew && t.tabs.count == 1)
        t.open(a, title: "all good?")
        #expect(t.active == a && t.showsNew && t.tabs.count == 1)
        t.new()
        t.asked(b, title: "and now?")
        #expect(t.active == b && !t.showsNew && t.tabs.map(\.title) == ["all good?", "and now?"])
    }

    @Test func closingShowsTheNeighbour() {
        var t = SideChatTabs()
        t.open(a, title: "a"); t.open(b, title: "b"); t.open(a, title: "a")
        let closed1 = t.close(a)
        #expect(closed1)
        #expect(t.active == b && t.tabs.map(\.id) == [b])
        t.new()
        let closed2 = t.close(nil)
        #expect(closed2)
        #expect(t.active == b && !t.showsNew)
    }

    @Test func closingAHiddenOneKeepsTheShownOne() {
        var t = SideChatTabs()
        t.open(a, title: "a"); t.open(b, title: "b")
        let closed1 = t.close(a)
        #expect(closed1)
        #expect(t.active == b)
    }

    @Test func theLastOneStaysForThePaneToClose() {
        var t = SideChatTabs()
        let closed1 = t.close(nil)
        #expect(!closed1)
        t.open(a, title: "a")
        let closed2 = t.close(a)
        #expect(!closed2)
        #expect(t.active == a)
    }
}
