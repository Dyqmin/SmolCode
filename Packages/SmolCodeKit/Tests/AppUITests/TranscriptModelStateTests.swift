import AppCore
import Foundation
import ReadModel
import SwiftUI
import Testing
@testable import AppUI
@testable import Runners

/// What the open transcript keeps beside its rows: what the user opened, and what the app looks up in it.
@MainActor
struct TranscriptModelStateTests {
    private func write(_ lines: [String], to url: URL? = nil) throws -> URL {
        let u = url ?? FileManager.default.temporaryDirectory.appending(path: "state-\(UUID().uuidString).jsonl")
        let h = FileManager.default.fileExists(atPath: u.path) ? try FileHandle(forWritingTo: u) : nil
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        if let h { try h.seekToEnd(); try h.write(contentsOf: data); try h.close() } else { try data.write(to: u) }
        return u
    }
    private func model(_ lines: [String]) async throws -> TranscriptModel {
        let m = TranscriptModel(sessionID: SessionID("s"), fileURL: try write(lines))
        await m.refresh()
        return m
    }
    private func json(_ s: String) -> String { String(decoding: try! JSONEncoder().encode(s), as: UTF8.self) }
    private func prompt(_ uuid: String, _ text: String = "go") -> String {
        #"{"type":"user","uuid":"\#(uuid)","message":{"role":"user","content":\#(json(text))},"promptSource":"typed","origin":{"kind":"human"}}"#
    }
    private func tool(_ uuid: String, _ id: String, _ name: String, _ input: String) -> String {
        #"{"type":"assistant","uuid":"\#(uuid)","message":{"id":"m\#(uuid)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
    }
    private func result(_ uuid: String, _ id: String, error: Bool = false) -> String {
        #"{"type":"user","uuid":"\#(uuid)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"ok","is_error":\#(error)}]}}"#
    }
    private func text(_ uuid: String, message: String, at time: String = "09:00") -> String {
        #"{"type":"assistant","uuid":"\#(uuid)","timestamp":"2026-12-28T\#(time):00.000Z","message":{"id":"\#(message)","role":"assistant","content":[{"type":"text","text":"T"}]}}"#
    }

    @Test func aRowsTimeIsItsLastLines() async throws {
        let m = try await model([prompt("p"), text("a", message: "m", at: "09:00")])
        let first = try #require(m.timestamp(of: m.rows[1]))
        _ = try write([text("b", message: "m", at: "09:05")], to: m.fileURL)
        await m.refresh()
        #expect(m.rows.count == 2)
        #expect(m.timestamp(of: m.rows[1])?.timeIntervalSince(first) == 300)
    }

    /// The copied conversation may hold a brief of its own.
    @Test func theLastBriefIsTheForks() async throws {
        let brief = { NestedBrief(background: "Why", task: $0).text }
        let m = try await model([prompt("p1", brief("old")), text("a", message: "m1"), prompt("p2", brief("new")), text("b", message: "m2"), prompt("p3")])
        #expect(m.briefRow() == m.rows[2].id)
        let none = try await model([prompt("p1")])
        #expect(none.briefRow() == nil)
    }

    @Test func startedSessionsAreFoundByTheirCalls() async throws {
        let name = "mcp__" + AppToolNames.server("session") + "__start_session"
        let m = try await model([prompt("p"), tool("a", "t1", name, #"{"title":"One"}"#), result("r", "t1"), text("b", message: "m")])
        let row = try #require(m.rows.first { if case .nestedSession = $0 { true } else { false } })
        #expect(m.nestedCalls == [.init(row: row.id, toolUse: "t1")])
        #expect(m.content(for: row) == .nestedSession(title: "One"))
        m.hide(m.rangeHidden(from: row))
        #expect(m.nestedCalls.isEmpty)
    }

    @Test func whatWasOpenedStaysForTheRowsBothHave() async throws {
        let lines = [prompt("p1"), tool("a", "t1", "Bash", #"{"command":"ls"}"#), result("r", "t1"), prompt("p2")]
        let old = try await model(lines), new = try await model(lines + [text("b", message: "m")])
        let kept = old.rows[1].id, own = new.rows.last!.id
        old.expanded = [kept]
        old.toggledSteps = [kept: [0]]
        old.visualHeights = [kept: 40]
        new.expanded = [own, new.rows[0].id]
        new.toggledSteps = [own: [1]]
        new.keepOpened(from: old)
        #expect(new.expanded == [kept, own])  // the first row is as it was in `old`: closed
        #expect(new.toggledSteps == [kept: [0], own: [1]] && new.visualHeights == [kept: 40])
    }

    @Test func failingStepsAreSplitOutAndJoinedAgain() async throws {
        let m = TranscriptModel(sessionID: SessionID("s"), fileURL: try write([
            prompt("p"), tool("a", "t1", "Bash", #"{"command":"ls"}"#), result("ra", "t1"),
            tool("b", "t2", "Bash", #"{"command":"no"}"#), result("rb", "t2", error: true)]), splitErrors: false)
        await m.refresh()
        func groups() -> [Int] { m.rows.compactMap { if case .toolRun(_, let steps, _) = m.content(for: $0) { steps.count } else { nil } } }
        #expect(groups() == [2])
        await m.setSplitErrors(true)
        #expect(groups() == [1, 1] && m.expanded.contains(m.rows.last!.id))
        await m.setSplitErrors(false)
        #expect(groups() == [2])
    }

    /// Another conversation may have the same rows at the same places.
    @Test func aRewriteWithTheSameRowsShowsItsOwnContent() async throws {
        func lines(_ x: String) -> [String] {
            [prompt("p", "go \(x)"), tool("e", "t1", "Edit", #"{"file_path":"/r/\#(x).ts","old_string":"x","new_string":"y"}"#), result("r", "t1"),
             text("b", message: "m")]
        }
        let m = try await model(lines("a"))
        let rows = m.rows, generation = m.generation
        #expect(m.turnChanges(for: rows.last!).map(\.path) == ["/r/a.ts"] && m.promptText(of: rows[0]) == "go a")
        try (lines("b").joined(separator: "\n") + "\n").write(to: m.fileURL, atomically: false, encoding: .utf8)
        await m.refresh()
        #expect(m.rows == rows && m.generation > generation)
        #expect(m.turnChanges(for: rows.last!).map(\.path) == ["/r/b.ts"] && m.promptText(of: rows[0]) == "go b")
    }

    /// The rewound prompts leave with the branch, so counting prompts can't tell that the new one arrived.
    @Test func aPromptSentAfterARewindIsSeenWhenItsLineArrives() async throws {
        func line(_ type: String, _ uuid: String, _ parent: String?) -> String {
            let p = parent.map { "\"\($0)\"" } ?? "null"
            let content = type == "user" ? #""role":"user","content":"\#(uuid)""# : #""id":"m\#(uuid)","role":"assistant","content":[{"type":"text","text":"T"}]"#
            return #"{"parentUuid":\#(p),"isSidechain":false,"type":"\#(type)","uuid":"\#(uuid)","message":{\#(content)}}"#
        }
        let m = try await model([line("user", "u1", nil), line("assistant", "a1", "u1"), line("user", "u2", "a1"), line("assistant", "a2", "u2")])
        m.hide(m.rangeHidden(from: m.rows[2]))
        m.notePromptSent()
        m.turnLive = true
        #expect(m.promptSent)
        _ = try write([line("user", "u3", "a1")], to: m.fileURL)
        await m.refresh()
        #expect(m.rows.count == 3 && !m.promptSent)
    }
}
