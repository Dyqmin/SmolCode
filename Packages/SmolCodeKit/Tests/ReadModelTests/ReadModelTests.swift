import Foundation
import TestFixtures
import Testing
@testable import ReadModel

private let manifest = Fixtures.manifest

private func url(_ scenario: String, cwd: String = "repoA") -> URL {
    Fixtures.transcript(cwd: manifest.cwds[cwd]!, session: manifest.sessions[scenario]!)
}

private func fileSize(_ url: URL) throws -> UInt64 {
    try UInt64(Data(contentsOf: url).count)
}

/// Scenario → cwd key, from scripts/make-fixtures.
private let scenarios: [(String, String)] = [
    ("basic", "repoA"), ("compaction", "repoA"), ("relocated", "repoASub"), ("errors", "repoB"),
    ("mixed", "repoB"), ("unknown", "other"), ("partial", "repoA"), ("subagent", "repoB"),
]

struct LineSnifferTests {
    @Test func findsTypeAtTheStart() {
        #expect(LineSniffer.topLevelType(Data(#"{"type":"api-request","x":1}"#.utf8)) == "api-request")
    }

    @Test func findsTypeAfterOtherKeys() {
        #expect(LineSniffer.topLevelType(Data(#"{"parentUuid":null,"isSidechain":false,"type":"user"}"#.utf8)) == "user")
    }

    @Test func ignoresNestedTypeKeys() {
        let line = #"{"message":{"type":"message","content":[{"type":"text"}]},"type":"assistant"}"#
        #expect(LineSniffer.topLevelType(Data(line.utf8)) == "assistant")
    }

    @Test func ignoresTypeInsideStringsAndEscapes() {
        let line = #"{"note":"\"type\":\"fake\" {","type":"real"}"#
        #expect(LineSniffer.topLevelType(Data(line.utf8)) == "real")
    }

    @Test func returnsNilWithoutType() {
        #expect(LineSniffer.topLevelType(Data(#"{"a":1}"#.utf8)) == nil)
        #expect(LineSniffer.topLevelType(Data(#"{"type":"tru"#.utf8)) == nil)
    }
}

struct TranscriptReaderTests {
    @Test func basicSessionMetadata() throws {
        let result = try TranscriptFileReader(fileURL: url("basic")).readMetadata()
        #expect(result.unsupported.isEmpty)
        let size = try fileSize(url("basic"))
        #expect(result.newOffset == size)
        let found = result.items.first { $0.isRealPrompt }
        let firstPrompt = try #require(found)
        #expect(firstPrompt.cwd == manifest.cwds["repoA"])
        #expect(firstPrompt.timestamp != nil)
        // Titles are appended late; the latest of each kind is found.
        let titles = result.items.compactMap(\.title)
        #expect(titles.contains(SessionTitle(source: .custom, text: "auth test fix")))
        #expect(titles.contains(SessionTitle(source: .ai, text: "Fix failing auth test")))
        #expect(titles.contains(SessionTitle(source: .agentName, text: "auth-fixer")))
        // The 1-hour cache write is visible in usage.
        #expect(result.items.contains { $0.usage?.cacheWriteTTL == .oneHour })
    }

    @Test func splitAssistantMessageSharesMessageID() throws {
        let entries = try TranscriptFileReader(fileURL: url("basic")).readEntries().items
        var linesPerMessage: [String: Int] = [:]
        for case .assistant(let m, _) in entries { linesPerMessage[m.messageID ?? "", default: 0] += 1 }
        #expect(linesPerMessage.values.contains { $0 > 1 })
        // uuids stay unique even when message.id repeats.
        let uuids = entries.compactMap(\.metadata?.uuid)
        #expect(Set(uuids).count == uuids.count)
    }

    @Test func toolUseAndToolResultsDecode() throws {
        let entries = try TranscriptFileReader(fileURL: url("errors", cwd: "repoB")).readEntries().items
        let toolUses = entries.flatMap { e -> [ContentBlock] in
            if case .assistant(_, let blocks) = e { return blocks.filter { if case .toolUse = $0 { true } else { false } } }
            return []
        }
        #expect(!toolUses.isEmpty)
        let results = entries.flatMap { e -> [ToolResult] in
            if case .toolResults(_, let r) = e { return r }
            return []
        }
        #expect(results.contains { $0.isError && $0.text.contains("STAGING_TOKEN") })
        if case .toolUse(_, let name, let input) = toolUses.first {
            #expect(name == "Bash")
            #expect(input["command"]?.stringValue == "npm run deploy")
        }
    }

    @Test func apiRequestLinesAreSkippedWithoutDecoding() throws {
        let data = try Data(contentsOf: url("compaction"))
        let apiLines = data.split(separator: 0x0A).filter { $0.starts(with: Data(#"{"type":"api-request"#.utf8)) }.count
        #expect(apiLines > 0)
        let full = try TranscriptFileReader(fileURL: url("compaction")).readEntries()
        #expect(full.skippedCount == apiLines)
        #expect(!full.items.contains { $0.metadata?.type.hasPrefix("api-request") == true })
    }

    @Test func compactionBoundaryAndSummary() throws {
        let reader = TranscriptFileReader(fileURL: url("compaction"))
        let entries = try reader.readEntries().items
        let boundary = entries.compactMap { e -> SystemEvent? in
            if case .system(_, let s) = e, s.subtype == "compact_boundary" { return s }
            return nil
        }.first
        #expect(boundary?.compact?.trigger == "auto")
        #expect(boundary?.compact?.preTokens == 216474)
        #expect(boundary?.compact?.logicalParentUuid != nil)
        let meta = try reader.readMetadata().items
        let foundSummary = meta.first { $0.isCompactSummary }
        let summary = try #require(foundSummary)
        #expect(!summary.isRealPrompt)
    }

    @Test func relocatedCwdIsRead() throws {
        let meta = try TranscriptFileReader(fileURL: url("relocated", cwd: "repoASub")).readMetadata().items
        #expect(meta.contains { $0.relocatedCwd == manifest.cwds["repoB"] })
    }

    @Test func mixedEntrypointsPerLine() throws {
        let meta = try TranscriptFileReader(fileURL: url("mixed", cwd: "repoB")).readMetadata().items
        let entrypoints = Set(meta.compactMap(\.entrypoint))
        #expect(entrypoints.isSuperset(of: ["cli", "sdk-cli"]))
    }

    @Test func unknownDataBecomesUnsupportedNeverAnError() throws {
        let reader = TranscriptFileReader(fileURL: url("unknown", cwd: "other"))
        let result = try reader.readEntries()
        let size = try fileSize(url("unknown", cwd: "other"))
        #expect(result.newOffset == size)
        let types = result.unsupported.map(\.type)
        #expect(types.contains("hologram-projection"))
        #expect(result.unsupported.count == 2)  // the unknown type and the malformed line
        // Unknown content blocks degrade per block.
        let hasUnknownBlock = result.items.contains { e in
            if case .assistant(_, let blocks) = e { return blocks.contains(.unsupported(type: "mystery_block")) }
            return false
        }
        #expect(hasUnknownBlock)
        // Raw bytes stay available on demand.
        let rawLine = try reader.rawLine(at: result.unsupported[0].offset)
        let raw = try #require(rawLine)
        #expect(LineSniffer.topLevelType(raw) == result.unsupported[0].type)
    }

    @Test func partialLastLineIsNotConsumed() throws {
        let source = url("partial")
        let data = try Data(contentsOf: source)
        let lastNewline = UInt64(try #require(data.lastIndex(of: 0x0A))) + 1
        let result = try TranscriptFileReader(fileURL: source).readEntries()
        #expect(result.newOffset == lastNewline)
        #expect(result.unsupported.isEmpty)

        // When claude finishes the line, reading from newOffset picks up exactly that line.
        let dir = try TempDir()
        let copy = dir.url.appending(path: "t.jsonl")
        let completion = #"ur."}]},"uuid":"done"}"# + "\n"
        try (data + Data(completion.utf8)).write(to: copy)
        let next = try TranscriptFileReader(fileURL: copy).readEntries(from: result.newOffset)
        #expect(next.items.count == 1)
        #expect(next.unsupported.isEmpty)
        let copySize = try fileSize(copy)
        #expect(next.newOffset == copySize)
    }

    @Test(arguments: [1, 7, 64, 1000])
    func chunkBoundariesDoNotChangeResults(chunkSize: Int) throws {
        for (scenario, cwd) in scenarios {
            let source = url(scenario, cwd: cwd)
            let expected = try TranscriptFileReader(fileURL: source).readEntries()
            let actual = try TranscriptFileReader(fileURL: source, chunkSize: chunkSize).readEntries()
            #expect(actual.items == expected.items, "\(scenario) @ \(chunkSize)")
            #expect(actual.newOffset == expected.newOffset)
            #expect(actual.skippedCount == expected.skippedCount)
        }
    }

    @Test func readingInTwoStepsEqualsReadingOnce() throws {
        for (scenario, cwd) in scenarios {
            let reader = TranscriptFileReader(fileURL: url(scenario, cwd: cwd))
            let whole = try reader.readMetadata()
            let middle = try #require(whole.items.dropFirst(whole.items.count / 2).first?.offset)
            let first = try reader.readMetadata(upTo: middle)
            let second = try reader.readMetadata(from: first.newOffset)
            #expect(first.items + second.items == whole.items, "\(scenario)")
            #expect(second.newOffset == whole.newOffset)
        }
    }

    @Test func singleEntryAtOffset() throws {
        let reader = TranscriptFileReader(fileURL: url("basic"))
        let all = try reader.readEntries().items
        for entry in all {
            let single = try reader.entry(at: entry.offset)
            #expect(single == entry)
        }
    }

    @Test func fileStateHoldsBothOffsets() {
        let state = TranscriptFileState(readOffset: 10, lastSeenOffset: 4, inode: 1, size: 10)
        #expect(state.lastSeenOffset <= state.readOffset)
    }
}

/// "A 50 MB file reads in bounded memory" (roadmap step 1).
struct LargeTranscriptTests {
    @Test func fiftyMegabytesReadInBoundedMemory() throws {
        let dir = try TempDir()
        let file = dir.url.appending(path: "large.jsonl")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        let blob = String(repeating: "x", count: 2 * 1024 * 1024)
        let apiLine = Data((#"{"type":"api-request","sessionId":"s","body":""# + blob + "\"}\n").utf8)
        let attachment = Data((#"{"parentUuid":null,"isSidechain":false,"type":"attachment","uuid":"a","attachment":{"type":"environment","content":""# + String(repeating: "y", count: 200_000) + "\"}}\n").utf8)
        var prompts = 0
        var written = 0
        while written < 50 * 1024 * 1024 {
            let prompt = Data((#"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"u\#(prompts)","timestamp":"2026-11-20T09:00:01.000Z","cwd":"/x","message":{"role":"user","content":"prompt \#(prompts)"}}"# + "\n").utf8)
            for line in [prompt, apiLine, attachment] { try handle.write(contentsOf: line); written += line.count }
            prompts += 1
        }
        try handle.close()

        let result = try TranscriptFileReader(fileURL: file).readMetadata()
        #expect(result.items.count == prompts)
        #expect(result.skippedCount == prompts * 2)
        #expect(result.newOffset == UInt64(written))
        // Skipped lines (2 MB api-request, 200 KB attachments) never get buffered past the sniff prefix + a chunk.
        #expect(result.peakLineBufferBytes <= LineScanner.defaultChunkSize + LineScanner.sniffLength)
    }
}

/// A temporary directory removed when the value is released.
final class TempDir {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "readmodel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}
