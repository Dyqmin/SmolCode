import AppCore
import Foundation
import Testing
@testable import Processes

@Test func ledgerEntryRoundTripsThroughJSON() throws {
    let entry = LedgerEntry(session: SessionID("s"), pgid: 42, pid: 42, startTime: Date(timeIntervalSince1970: 0))
    let decoded = try JSONDecoder().decode(LedgerEntry.self, from: JSONEncoder().encode(entry))
    #expect(decoded == entry)
}
