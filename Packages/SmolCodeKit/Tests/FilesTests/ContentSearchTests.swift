import Foundation
import Testing
@testable import Files

struct ContentSearchTests {
    @Test func parsesAMatchWithUTF16Ranges() throws {
        let line = #"{"type":"match","data":{"path":{"text":"src/a.ts"},"lines":{"text":"café = () => café\n"},"line_number":12,"absolute_offset":0,"submatches":[{"match":{"text":"café"},"start":0,"end":5},{"match":{"text":"café"},"start":14,"end":19}]}}"#
        let match = try #require(ContentSearch.parse(Data(line.utf8)))
        #expect(match.path == "src/a.ts")
        #expect(match.line == 12)
        #expect(match.text == "café = () => café")
        // "é" is 2 bytes in UTF-8 but 1 unit in UTF-16.
        #expect(match.ranges == [0..<4, 13..<17])
    }

    @Test func ignoresOtherEventsAndGarbage() {
        #expect(ContentSearch.parse(Data(#"{"type":"begin","data":{"path":{"text":"a"}}}"#.utf8)) == nil)
        #expect(ContentSearch.parse(Data(#"{"type":"summary","data":{}}"#.utf8)) == nil)
        #expect(ContentSearch.parse(Data("not json".utf8)) == nil)
    }

    @Test func decodesBase64Paths() throws {
        let path = Data("weird.txt".utf8).base64EncodedString()
        let line = #"{"type":"match","data":{"path":{"bytes":"\#(path)"},"lines":{"text":"x\n"},"line_number":1,"submatches":[]}}"#
        #expect(try #require(ContentSearch.parse(Data(line.utf8))).path == "weird.txt")
    }

    @Test func clipsALongLineAroundItsFirstMatch() {
        let text = String(repeating: "x", count: 5000) + "NEEDLE" + String(repeating: "y", count: 5000)
        var match = ContentMatch(path: "a", line: 1, text: text, ranges: [5000..<5006])
        ContentSearch.clip(&match)
        #expect(match.text.utf16.count == ContentSearch.lineLimit)
        #expect(match.textOffset == 5000 - ContentSearch.lineLimit / 4)
        let local = match.ranges[0].lowerBound - match.textOffset
        #expect((match.text as NSString).substring(with: NSRange(location: local, length: 6)) == "NEEDLE")
    }

    @Test func argumentsFollowTheOptions() {
        let plain = ContentSearch.arguments(ContentQuery(text: "-x"))
        #expect(plain.contains("--fixed-strings") && plain.contains("--ignore-case") && !plain.contains("--word-regexp"))
        #expect(plain.suffix(2) == ["--regexp", "-x"])  // a query starting with "-" isn't an option
        let regex = ContentSearch.arguments(ContentQuery(text: "a.b", caseSensitive: true, wholeWord: true, regex: true))
        #expect(!regex.contains("--fixed-strings") && regex.contains("--case-sensitive") && regex.contains("--word-regexp"))
    }

    // MARK: A real run (needs ripgrep)

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "content-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appending(path: "src"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appending(path: "node_modules/pkg"), withIntermediateDirectories: true)
        try "let needle = 1\nnothing\nNeedle again\n".write(to: dir.appending(path: "src/a.ts"), atomically: true, encoding: .utf8)
        try "needle\n".write(to: dir.appending(path: ".hidden.txt"), atomically: true, encoding: .utf8)
        try "needle\n".write(to: dir.appending(path: "node_modules/pkg/index.js"), atomically: true, encoding: .utf8)
        return dir
    }

    private func collect(_ query: ContentQuery, in dir: URL, rg: URL) async throws -> [ContentMatch] {
        var all: [ContentMatch] = []
        for try await batch in ContentSearch.run(query, in: dir, ripgrep: rg) { all += batch }
        return all.sorted { ($0.path, $0.line) < ($1.path, $1.line) }
    }

    @Test(.enabled(if: ContentSearch.ripgrep() != nil)) func findsMatchesLikeTheTreeShowsFiles() async throws {
        let rg = try #require(ContentSearch.ripgrep())
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let found = try await collect(ContentQuery(text: "needle"), in: dir, rg: rg)
        #expect(found.map(\.id) == [".hidden.txt:1", "src/a.ts:1", "src/a.ts:3"])
        let exact = try await collect(ContentQuery(text: "Needle", caseSensitive: true), in: dir, rg: rg)
        #expect(exact.map(\.id) == ["src/a.ts:3"])
    }

    @Test(.enabled(if: ContentSearch.ripgrep() != nil)) func aBadPatternThrowsRipgrepsMessage() async throws {
        let rg = try #require(ContentSearch.ripgrep())
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        await #expect(throws: ContentSearch.Failure.self) {
            _ = try await collect(ContentQuery(text: "(", regex: true), in: dir, rg: rg)
        }
        #expect(try await collect(ContentQuery(text: "("), in: dir, rg: rg).isEmpty)  // literal: no match, no error
    }

    @Test(.enabled(if: ContentSearch.ripgrep() != nil)) func stopsAtTheLimit() async throws {
        let rg = try #require(ContentSearch.ripgrep())
        let dir = FileManager.default.temporaryDirectory.appending(path: "content-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for i in 0..<20 {
            try String(repeating: "hit\n", count: 150).write(to: dir.appending(path: "f\(i).txt"), atomically: true, encoding: .utf8)
        }
        let found = try await collect(ContentQuery(text: "hit"), in: dir, rg: rg)
        #expect(found.count == ContentSearch.matchLimit)
    }
}
