import Foundation
import TestFixtures
import Testing

/// Guards the generated fixtures themselves, so later ReadModel tests can trust them.
struct FixtureSanityTests {
    private func transcripts() throws -> [URL] {
        let projects = Fixtures.claudeHome.appending(path: "projects")
        let enumerator = try #require(FileManager.default.enumerator(at: projects, includingPropertiesForKeys: nil))
        return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" && !$0.path.contains("/subagents/") }
    }

    @Test func everyScenarioHasATranscript() throws {
        let manifest = Fixtures.manifest
        #expect(manifest.cliVersion == "2.1.332")
        let files = Set(try transcripts().map { $0.deletingPathExtension().lastPathComponent })
        for (name, id) in manifest.sessions where name != "rewritten" {
            #expect(files.contains(id), "missing transcript for \(name)")
        }
    }

    @Test func onlyTheIntentionalLinesAreInvalidJSON() throws {
        let manifest = Fixtures.manifest
        for url in try transcripts() {
            let data = try Data(contentsOf: url)
            let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
            let invalid = lines.filter { (try? JSONSerialization.jsonObject(with: Data($0))) == nil }.count
            let id = url.deletingPathExtension().lastPathComponent
            let expected = (id == manifest.sessions["unknown"] || id == manifest.sessions["partial"]) ? 1 : 0
            #expect(invalid == expected, "\(url.lastPathComponent): \(invalid) invalid lines")
        }
    }

    @Test func partialTranscriptHasNoTrailingNewline() throws {
        let manifest = Fixtures.manifest
        let url = Fixtures.transcript(cwd: manifest.cwds["repoA"]!, session: manifest.sessions["partial"]!)
        let data = try Data(contentsOf: url)
        #expect(data.last != UInt8(ascii: "\n"))
    }

    @Test func rewrittenFileShrinks() throws {
        let before = try Data(contentsOf: Fixtures.rewrite.appending(path: "before.jsonl")).count
        let after = try Data(contentsOf: Fixtures.rewrite.appending(path: "after.jsonl")).count
        #expect(after < before)
    }
}
