import AppCore
import AppKit
import Foundation
import TestFixtures
import Testing
@testable import AppUI

/// An edited, rewound or forked prompt keeps its images (ADR 0182).
@MainActor
struct PromptImageReuseTests {
    private func png(_ color: NSColor) throws -> Data {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<4 { for y in 0..<4 { rep.setColor(color, atX: x, y: y) } }
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    private func transcript(_ images: [Data], in dir: URL) async throws -> TranscriptModel {
        let blocks = images.map {
            #"{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#($0.base64EncodedString())"}}"#
        }.joined(separator: ",")
        let line = #"{"parentUuid":null,"isSidechain":false,"type":"user","uuid":"u1","timestamp":"2026-12-22T09:00:00.000Z","sessionId":"s","message":{"role":"user","content":[\#(blocks),{"type":"text","text":"what is this"}]}}"#
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "images.jsonl")
        try Data((line + "\n").utf8).write(to: url)
        let model = TranscriptModel(sessionID: SessionID("s"), fileURL: url)
        await model.refresh()
        return model
    }

    private func waiting(_ model: AppModel) -> [Data] {
        model.composer.images(of: model.selectedSessionID).compactMap { if case .image(let image) = $0.source { image.data } else { nil } }
    }

    @Test func aPromptsImagesGoBackToTheComposerOnceEach() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "image-reuse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        let model = try AppModel(paths: AppPaths(claudeProjects: Fixtures.claudeHome.appending(path: "projects"), support: support),
                                 inMemoryIndex: true, defaults: MemoryDefaults())
        await model.indexInBackground()
        let images = [try png(.red), try png(.blue)]
        let t = try await transcript(images, in: support)
        // Rows are decoded off the main thread.
        for _ in 0..<200 where t.promptImages(of: t.rows[0]).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let shown = t.promptImages(of: t.rows[0])
        #expect(await ShownImage.originals(of: shown).map(\.data) == images)

        await model.forks.fork(SessionID(Fixtures.manifest.sessions["basic"]!), at: "x", draft: "what is this", images: shown)
        for _ in 0..<200 where model.composer.images(of: model.selectedSessionID).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(waiting(model) == images)
        #expect(model.composer.prefill == "what is this")

        await model.composer.bringBack(shown, to: try #require(model.selectedSessionID))
        #expect(waiting(model) == images)
    }

    @Test func anImageThatCantBeReadIsMissingNotReplaced() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "image-reuse-\(UUID().uuidString)")
        let t = try await transcript([try png(.red)], in: support)
        for _ in 0..<200 where t.promptImages(of: t.rows[0]).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let shown = t.promptImages(of: t.rows[0])
        #expect(shown.count == 1)
        try FileManager.default.removeItem(at: support)
        #expect(await ShownImage.originals(of: shown).isEmpty)
    }
}
