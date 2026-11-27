import Testing
@testable import AppUI

struct StatusStripTests {
    @Test func theSettingKeepsItemsInAFixedOrder() {
        #expect(StatusItem.shown(StatusItem.defaultValue) == [.context, .fiveHour, .weekly])
        let withCache = StatusItem.toggled(.cache, on: true, in: StatusItem.defaultValue)
        #expect(withCache == "context,fiveHour,weekly,cache")
        let noContext = StatusItem.toggled(.context, on: false, in: withCache)
        #expect(StatusItem.shown(noContext) == [.fiveHour, .weekly, .cache])
        #expect(StatusItem.shown("") == [] && StatusItem.shown("bogus,weekly") == [.weekly])
    }
}

struct SessionCardsTests {
    @Test func modelNamesReadLikeTheDesktopApp() {
        #expect(ModelName.display("claude-opus-5-5") == "Opus 5.5")
        #expect(ModelName.display("claude-sonnet-5-5[1m]") == "Sonnet 5.5 (1M)")
        #expect(ModelName.display("claude-haiku-5-5-20261001") == "Haiku 5.5")
        #expect(ModelName.display("opus") == "Opus")
    }

    @Test func cardsOnlyShowBesideTheColumn() {
        // 680 column + 48 margins + 2 × (240 + 16) = 1240.
        #expect(SessionCardsView.fits(width: 1240, readableWidth: 680))
        #expect(!SessionCardsView.fits(width: 1100, readableWidth: 680))
    }
}
