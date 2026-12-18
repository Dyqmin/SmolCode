import Foundation
import Testing
@testable import AppUI

/// The sidebar row's "5m ago" and when it next changes, so a row wakes only then.
struct RelativeTimeTests {
    private let date = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func agoReadsLikeTheDesktopApp() {
        #expect(RelativeTime.ago(date, now: date.addingTimeInterval(30)) == "now")
        #expect(RelativeTime.ago(date, now: date.addingTimeInterval(5 * 60 + 10)) == "5m ago")
        #expect(RelativeTime.ago(date, now: date.addingTimeInterval(3 * 3600)) == "3h ago")
        #expect(RelativeTime.ago(date, now: date.addingTimeInterval(2 * 86_400)) == "2d ago")
        #expect(!RelativeTime.ago(date, now: date.addingTimeInterval(8 * 86_400)).contains("ago"))
    }

    @Test func nextChangeIsWhereTheLabelMoves() {
        #expect(RelativeTime.nextChange(after: date.addingTimeInterval(10), for: date) == date.addingTimeInterval(60))
        #expect(RelativeTime.nextChange(after: date.addingTimeInterval(5 * 60 + 10), for: date) == date.addingTimeInterval(6 * 60))
        #expect(RelativeTime.nextChange(after: date.addingTimeInterval(3600 + 5), for: date) == date.addingTimeInterval(2 * 3600))
        #expect(RelativeTime.nextChange(after: date.addingTimeInterval(6 * 86_400 + 5), for: date) == date.addingTimeInterval(7 * 86_400))
        #expect(RelativeTime.nextChange(after: date.addingTimeInterval(7 * 86_400), for: date) == nil)
    }

    /// A finite schedule makes SwiftUI poll every frame for its last entry: it always ends on `.distantFuture`.
    @Test func scheduleEndsOnDistantFuture() {
        func entries(_ date: Date?, from start: Date) -> [Date] {
            Array(RelativeTime.Schedule(date: date).entries(from: start, mode: .normal).prefix(1000))
        }
        let old = entries(date, from: date.addingTimeInterval(30 * 86_400))
        #expect(old == [date.addingTimeInterval(30 * 86_400), .distantFuture])
        #expect(entries(nil, from: date) == [date, .distantFuture])
        let recent = entries(date, from: date.addingTimeInterval(10))
        #expect(recent.last == .distantFuture)
        #expect(recent[1] == date.addingTimeInterval(60.001))
        #expect(recent.count == 1 + 60 + 23 + 6 + 1)  // start, minutes to 1 h, hours to 1 d, days to 7 d (a date), the end
    }
}
