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
