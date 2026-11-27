import Foundation
import TestFixtures
import Testing
@testable import ReadModel

private let manifest = Fixtures.manifest
private func url(_ scenario: String, _ cwd: String) -> URL {
    Fixtures.transcript(cwd: manifest.cwds[cwd]!, session: manifest.sessions[scenario]!)
}

private func outline(_ u: URL, unsupported: Bool = false) throws -> [TranscriptRow] {
    var b = TranscriptOutlineBuilder(includeUnsupported: unsupported)
    try TranscriptFileReader(fileURL: u).extendOutline(&b)
    return b.rows
}

struct TranscriptOutlineTests {
    @Test func splitAssistantMessageIsOneRow() throws {
        let rows = try outline(url("basic", "repoA"))
        let messages = rows.compactMap { r -> [ByteOffset]? in
            if case .assistantMessage(_, let offsets) = r { return offsets }
            return nil
        }
        #expect(messages.contains { $0.count > 1 })
        guard case .prompt = rows.first else { Issue.record("first row should be the prompt"); return }
        // Every message.id appears in exactly one row.
        let ids = rows.compactMap { r -> String? in if case .assistantMessage(let id, _) = r { id } else { nil } }
        #expect(Set(ids).count == ids.count)
    }

    @Test func toolRunsCollapseAndResultsAttach() throws {
        let rows = try outline(url("basic", "repoA"))
        let runs = rows.compactMap { r -> [ToolStep]? in if case .toolRun(let s, _) = r { s } else { nil } }
        #expect(!runs.isEmpty)
        #expect(runs.flatMap { $0 }.allSatisfy { $0.resultOffset != nil })
    }

    @Test func errorsNeverCollapse() throws {
        let rows = try outline(url("errors", "repoB"))
        let failing = rows.compactMap { r -> [ToolStep]? in if case .toolRun(let s, true) = r { s } else { nil } }
        #expect(!failing.isEmpty)
        #expect(failing.allSatisfy { $0.count == 1 && $0[0].isError })
    }

    @Test func compactionMarkerAndCollapsedSummary() throws {
        let rows = try outline(url("compaction", "repoA"))
        let compactionIndex = try #require(rows.firstIndex { if case .compaction = $0 { true } else { false } })
        guard case .compactSummary = rows[compactionIndex + 1] else { Issue.record("summary must follow the marker"); return }
    }

    @Test func unsupportedRowsOnlyInDebug() throws {
        let u = url("unknown", "other")
        #expect(!(try outline(u)).contains { if case .unsupported = $0 { true } else { false } })
        #expect(try outline(u, unsupported: true).contains { if case .unsupported = $0 { true } else { false } })
    }

    @Test func incrementalEqualsWhole() throws {
        for (scenario, cwd) in [("basic", "repoA"), ("errors", "repoB"), ("compaction", "repoA"), ("mixed", "repoB")] {
            let u = url(scenario, cwd)
            let whole = try outline(u)
            let size = UInt64(try Data(contentsOf: u).count)
            for cut in stride(from: UInt64(0), to: size, by: 997) {
                var b = TranscriptOutlineBuilder()
                let reader = TranscriptFileReader(fileURL: u)
                b.readOffset = try reader.forEachMetadata(from: 0, upTo: cut, { b.append($0) })
                try reader.extendOutline(&b)
                #expect(b.rows == whole, "\(scenario) cut at \(cut)")
            }
        }
    }

    @Test func summaryText() {
        func step(_ n: String, done: Bool = true, error: Bool = false) -> ToolStep {
            ToolStep(name: n, toolUseID: nil, callOffset: 0, resultOffset: done ? 1 : nil, isError: error)
        }
        #expect(ToolRunSummary.text(for: [step("Read"), step("Read"), step("Edit"), step("Bash")]) == "Read 2 files · edited 1 file · ran 1 command ✓")
        #expect(ToolRunSummary.text(for: [step("Bash", error: true)]) == "Ran 1 command ✗")
        #expect(ToolRunSummary.text(for: [step("Grep", done: false)]) == "Searched 1× …")
    }
}
