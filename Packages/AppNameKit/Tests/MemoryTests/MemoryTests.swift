import Diagnostics
import XCTest

/// Memory budget tests (ADR 0012, docs/product/principles.md). Placeholder: the real scenarios
/// (launch, huge transcript, Workspace switch, spawn/kill cycles) arrive with Milestone 1.
final class MemoryTests: XCTestCase {
    func testFootprintIsReadable() throws {
        XCTAssertNotNil(MemoryFootprint.current())
    }

    func testPlaceholderMemoryMetric() {
        measure(metrics: [XCTMemoryMetric()]) {
            _ = (0..<10_000).map { $0 }
        }
    }
}
