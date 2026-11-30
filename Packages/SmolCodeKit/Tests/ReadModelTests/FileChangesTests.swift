import AppCore
import Foundation
import TestFixtures
import Testing
@testable import ReadModel

private let manifest = Fixtures.manifest
private func url(_ scenario: String, _ cwd: String) -> URL {
    Fixtures.transcript(cwd: manifest.cwds[cwd]!, session: manifest.sessions[scenario]!)
}

struct FileChangesTests {
    @Test func editsAreGroupedPerFileInOrder() throws {
        let changes = try FileChanges.read(TranscriptFileReader(fileURL: url("basic", "repoA")))
        #expect(changes.map { URL(fileURLWithPath: $0.path).lastPathComponent } == ["auth.ts"])
        let edit = try #require(changes.first?.edits.first)
        #expect(edit.kind == .edit && !edit.failed)
        #expect(edit.lines == [DiffLine(kind: .removed, text: "a"), DiffLine(kind: .added, text: "b")])
        #expect(changes[0].added == 1 && changes[0].removed == 1)
    }

    @Test func aFailedWriteIsMarkedAndNotCounted() throws {
        let changes = try FileChanges.read(TranscriptFileReader(fileURL: url("errors", "repoB")))
        let env = try #require(changes.first { $0.path.hasSuffix(".env") })
        #expect(env.edits.first?.kind == .write)
        #expect(env.edits.first?.failed == true)
        #expect(env.added == 0)
    }

    @Test func lineDiffKeepsContextInReadingOrder() {
        let lines = LineDiff.lines(old: "a\nb\nc\n", new: "a\nB\nc\nd\n")
        #expect(lines.map(\.kind) == [.context, .removed, .added, .context, .added])
        #expect(lines.map(\.text) == ["a", "b", "B", "c", "d"])
        #expect(LineDiff.lines(old: "", new: "x").map(\.kind) == [.added])
    }

    @Test func multiEditYieldsOneEditPerChange() {
        let input: JSONValue = .object(["file_path": .string("/f.swift"), "edits": .array([
            .object(["old_string": .string("1"), "new_string": .string("2")]),
            .object(["old_string": .string("3"), "new_string": .string("4"), "replace_all": .bool(true)]),
        ])])
        let edits = FileChanges.edits(name: "MultiEdit", id: "t", input: input, offset: 0, failed: false)
        #expect(edits.count == 2 && edits[1].1.replaceAll)
    }

    @Test func editsAreNumberedFromWhereTheNewSnippetSitsNow() throws {
        let input: JSONValue = ["file_path": "/p/a.js", "old_string": "x\nold\ny", "new_string": "x\nnew1\nnew2\ny"]
        let edits = FileChanges.edits(name: "Edit", id: "t", input: input, offset: 0, failed: false)
        let missing: JSONValue = ["file_path": "/p/a.js", "old_string": "gone", "new_string": "not here"]
        let other = FileChanges.edits(name: "Edit", id: "u", input: missing, offset: 1, failed: false)
        let change = FileChange(path: "/p/a.js", edits: edits.map(\.1) + other.map(\.1))
        let numbered = FileChanges.numbered([change]) { _ in "a\nb\nx\nnew1\nnew2\ny\nz\n" }[0]
        let lines = numbered.edits[0].lines
        #expect(numbered.edits[0].startLine == 3)
        #expect(lines.map(\.oldNumber) == [3, 4, nil, nil, 5])
        #expect(lines.map(\.newNumber) == [3, nil, 4, 5, 6])
        #expect(numbered.edits[1].startLine == nil && numbered.edits[1].lines.allSatisfy { $0.newNumber == nil })
    }
}
