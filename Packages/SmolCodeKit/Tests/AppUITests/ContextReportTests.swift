import AppCore
import Foundation
import Testing
@testable import AppUI

/// Claude Code's `get_context_usage` reply as the app's own report (ADR 0232).
struct ContextReportTests {
    private func report(_ json: String) throws -> ContextReport {
        ContextReport(claude: try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))
    }

    @Test func readsTheClisReply() throws {
        let report = try report("""
        {"model":"m","totalTokens":1500,"maxTokens":200000,"percentage":1,"autoCompactThreshold":167000,"isAutoCompactEnabled":true,
         "categories":[{"id":"messages","name":"Messages","tokens":1500},{"name":"Free space","tokens":100,"kind":"free"},
                       {"id":"b","name":"Buffer","tokens":2,"kind":"buffer"},{"id":"d","name":"MCP","tokens":3,"kind":"deferred"},{"name":"no tokens"}]}
        """)
        #expect(report.model == "m" && report.total == 1500 && report.window == 200_000 && report.percentage == 1 && report.autoCompactsAt == 167_000)
        #expect(report.categories.map(\.id) == ["messages", "Free space", "b", "d"])
        #expect(report.categories.map(\.kind) == [.used, .free, .buffer, .deferred])
    }

    @Test func whatIsMissingOrNewIsNoError() throws {
        let report = try report(#"{"autoCompactThreshold":5,"isAutoCompactEnabled":false,"categories":[{"name":"X","tokens":1,"kind":"new"}]}"#)
        #expect(report.total == 0 && report.model == nil && report.autoCompactsAt == nil && report.categories.first?.kind == .used)
    }
}
