import AppCore
import Foundation
import Testing
@testable import ReadModel

/// Images in prompts (cli-facts, "Images in prompts"; ADR 0170).
struct PromptImagesTests {
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
    static var b64: String { png.base64EncodedString() }

    /// The desktop app's shape: images first, then the text; the TUI's: text with `[Image #1]`, then images.
    static var lines: [String] {
        [
            #"{"type":"user","uuid":"a","sessionId":"s","imagePasteIds":[1],"origin":{"kind":"human"},"message":{"role":"user","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(b64)"}},{"type":"text","text":"what is this"}]}}"#,
            #"{"type":"user","uuid":"b","parentUuid":"a","sessionId":"s","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(b64)"}},{"type":"image","source":{"type":"base64","media_type":"image/jpeg","data":"\#(b64)"}}]}}"#,
            #"{"type":"user","uuid":"c","parentUuid":"b","sessionId":"s","message":{"role":"user","content":[{"type":"text","text":"look [Image #1]"},{"type":"image","source":{"type":"base64","media_type":"image/webp","data":"\#(b64)"}}]}}"#,
        ]
    }

    static func file() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "images-\(UUID().uuidString).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        return url
    }

    @Test func promptsWithImagesAreRealPromptsAndCountTheirImages() throws {
        let url = try Self.file()
        defer { try? FileManager.default.removeItem(at: url) }
        let meta = try TranscriptFileReader(fileURL: url).readMetadata().items
        #expect(meta.map(\.isRealPrompt) == [true, true, true])
        #expect(meta.map(\.promptText) == ["what is this", "", "look [Image #1]"])
        #expect(meta.map(\.imageCount) == [1, 2, 1])
        let entries = try TranscriptFileReader(fileURL: url).readEntries().items
        #expect(entries.compactMap(\.metadata).map(\.imageCount) == [1, 2, 1])
        guard case .userPrompt(_, let text) = entries[1] else { Issue.record("not a prompt"); return }
        #expect(text.isEmpty)
    }

    @Test func imagesAreReadFromTheLineOnDemand() throws {
        let url = try Self.file()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = TranscriptFileReader(fileURL: url)
        let offsets = try reader.readMetadata().items.map(\.offset)
        let second = PromptImages.read(reader, at: offsets[1])
        #expect(second.map(\.mediaType) == ["image/png", "image/jpeg"])
        #expect(second.allSatisfy { $0.data == Self.png })
        #expect(PromptImages.read(reader, at: offsets[2]).map(\.mediaType) == ["image/webp"])
    }

    @Test func otherBlocksAndBadDataAreSkipped() {
        let line = #"{"type":"user","message":{"content":[{"type":"text","text":"x"},{"type":"image","source":{"type":"url","url":"https://x"}},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(Self.b64)"}}]}}"#
        #expect(PromptImages.decode(line: Data(line.utf8)).count == 1)
        #expect(PromptImages.decode(line: Data("not json".utf8)).isEmpty)
        #expect(PromptImages.decode(line: Data(#"{"type":"user","message":{"content":"plain"}}"#.utf8)).isEmpty)
    }

    @Test func toolResultImagesAreNotPromptImages() throws {
        let line = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(Self.b64)"}}]}]}}"#
        let url = FileManager.default.temporaryDirectory.appending(path: "tr-\(UUID().uuidString).jsonl")
        try Data((line + "\n").utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let m = try #require(try TranscriptFileReader(fileURL: url).readMetadata().items.first)
        #expect(!m.isRealPrompt && m.imageCount == 0)
    }

    @Test func toolResultImagesAreCountedAndReadByCall() throws {
        let img = #"{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(Self.b64)"}}"#
        let line = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"a","content":[{"type":"text","text":"shot"},\#(img)]},{"type":"tool_result","tool_use_id":"b","content":[\#(img),\#(img)]},{"type":"tool_result","tool_use_id":"c","content":"plain"}]}}"#
        let url = FileManager.default.temporaryDirectory.appending(path: "tr-\(UUID().uuidString).jsonl")
        try Data((line + "\n").utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = TranscriptFileReader(fileURL: url)
        guard case .toolResults(_, let results)? = try reader.readEntries().items.first else { Issue.record("no results"); return }
        #expect(results.map(\.imageCount) == [1, 2, 0])
        #expect(results.map(\.text) == ["shot", "", "plain"])
        #expect(PromptImages.read(reader, at: 0, toolUseID: "a").count == 1)
        #expect(PromptImages.read(reader, at: 0, toolUseID: "b").map(\.data) == [Self.png, Self.png])
        #expect(PromptImages.read(reader, at: 0, toolUseID: "c").isEmpty)
    }
}
