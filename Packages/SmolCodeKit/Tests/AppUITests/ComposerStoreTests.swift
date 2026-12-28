import AppCore
import AppKit
import Foundation
import Runners
import TestFixtures
import Testing
@testable import AppUI

/// What waits in the composer belongs to its Session (ADR 0232), and goes with that Session's next message only.
@MainActor
struct ComposerStoreTests {
    private let a = SessionID("a"), b = SessionID("b")

    /// Told apart by its size.
    private func image(side: Int) throws -> PromptImage {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return PromptImage(mediaType: "image/png", data: try #require(rep.representation(using: .png, properties: [:])))
    }

    @Test func itGoesInFrontOfTheMessageOnce() throws {
        let composer = ComposerStore { Issue.record("\($0)") }
        composer.quote(" a reply\u{200B} ", for: a)
        composer.attachExcerpt(path: "src/x.swift", lines: 3...4, text: "code\n", for: a)
        composer.attachExcerpt(path: "/else/y.swift", lines: 7...7, text: "other", for: a)
        composer.addComment(path: "z.py", lines: 2...2, code: "print()", text: "why?", for: a)
        composer.quote("not this one", for: b)
        let sent = composer.take(into: "Hello", for: a, folder: URL(fileURLWithPath: "/repo"))
        let parts = ["> a reply", "/repo/src/x.swift:L3", "/else/y.swift:L7", "z.py", "why?", "Hello"]
        let places = try parts.map { try #require(sent.range(of: $0), "\($0) in \(sent)").lowerBound }
        #expect(places == places.sorted())
        #expect(!sent.contains("not this one") && composer.quotes(of: b) == ["not this one"])
        #expect(composer.quotes(of: a).isEmpty && composer.excerpts(of: a).isEmpty && composer.comments(of: a).isEmpty)
        #expect(composer.take(into: "Again", for: a, folder: nil) == "Again")
    }

    @Test func emptyOnesArentKept() throws {
        let composer = ComposerStore { Issue.record("\($0)") }
        composer.quote(" \n", for: a)
        composer.attachExcerpt(path: "x", lines: 1...1, text: " \n", for: a)
        composer.addComment(path: "x", lines: 1...1, code: "", text: " ", for: a)
        #expect(composer.focusRequest == 0)
        #expect(composer.take(into: "Hello", for: a, folder: nil) == "Hello")

        composer.addComment(path: "x", lines: 1...1, code: "", text: "note", for: a)
        let comment = try #require(composer.comments(of: a).first)
        composer.editComment(comment.id, text: "better", for: a)
        #expect(composer.comments(of: a).map(\.text) == ["better"])
        composer.editComment(comment.id, text: " ", for: a)
        #expect(composer.comments(of: a).isEmpty)
        composer.quote("one", for: a)
        composer.removeQuote(at: 3, for: a)
        #expect(composer.quotes(of: a) == ["one"] && composer.quotes(of: nil).isEmpty)
        composer.removeQuote(at: 0, for: a)
        #expect(composer.quotes(of: a).isEmpty)
    }

    @Test func whatWaitsIsCountedByKind() throws {
        let composer = ComposerStore { Issue.record("\($0)") }
        let shell = ShellCommandStore(defaults: MemoryDefaults(), services: { nil }, onLongCommandEnd: {})
        func waiting(_ id: SessionID?) -> ComposerWaiting { ComposerWaiting(for: id, in: composer, shell) }
        composer.quote("one", for: a)
        composer.attachExcerpt(path: "x", lines: 1...1, text: "code", for: a)
        #expect(waiting(a) == ComposerWaiting(quotes: 1, excerpts: 1))
        #expect(!waiting(a).goesAlone && waiting(a).attachments == 2)
        composer.attach([try image(side: 4)], for: a)
        #expect(waiting(a).goesAlone && waiting(a).attachments == 3)
        composer.addComment(path: "x", lines: 1...1, code: "", text: "note", for: b)
        #expect(waiting(b).goesAlone && waiting(b).attachments == 0 && waiting(b).comments == 1)
        #expect(waiting(nil) == ComposerWaiting())
    }

    @Test func imagesWaitForTheirSession() async throws {
        var errors: [String] = []
        let composer = ComposerStore { errors.append($0) }
        let small = try image(side: 4), large = try image(side: 8)
        try #require(small.data != large.data)
        composer.attach([small], for: a)
        composer.attach([large], for: b)
        #expect(errors.isEmpty)
        // One that's there already isn't added again.
        await composer.bringBack(composer.images(of: a) + composer.images(of: b), to: a)
        #expect(composer.takeImages(for: a).map(\.data) == [small.data, large.data])
        #expect(composer.takeImages(for: a).isEmpty && composer.images(of: b).count == 1)
        composer.attach([PromptImage(mediaType: "image/png", data: Data("no image".utf8))], for: a)
        #expect(errors == ["Couldn't read an image."] && composer.images(of: a).isEmpty)
    }

    /// A prompt takes what waits for the Session it goes to, and leaves the others' alone.
    @Test func sendingTakesOnlyTheSelectedSessions() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "composer-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "codex"), withIntermediateDirectories: true)
        let paths = AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex"))
        let model = try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults())
        let launcher = InMemoryLauncher()
        model.harnesses.claude.launcher = launcher
        let first = model.startNewSession(folder: root)
        model.composer.quote("for the first", for: first)
        let second = model.startNewSession(folder: root)
        model.setDraftHarness(.claudeCode, for: second)
        model.composer.quote("for the second", for: second)
        await model.sendTyped("Hello")
        #expect(launcher.connection.written.contains { $0.contains("for the second") && $0.contains("Hello") })
        #expect(!launcher.connection.written.contains { $0.contains("for the first") })
        #expect(model.composer.quotes(of: first) == ["for the first"] && model.composer.quotes(of: second).isEmpty)
        await model.services.pool.shutdownAll()
    }

    /// Another Session selected right after Return: the prompt and what waited with it still go to the one it was typed in.
    @Test func aPromptGoesToTheSessionItWasTypedIn() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "composer-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = AppPaths(claudeProjects: root.appending(path: "projects"), support: root, codexHome: root.appending(path: "codex"))
        let model = try AppModel(paths: paths, inMemoryIndex: true, defaults: MemoryDefaults())
        let launcher = ManyLauncher()
        model.harnesses.claude.launcher = launcher
        let other = model.startNewSession(folder: root)
        model.composer.quote("for the other", for: other)
        let typedIn = model.startNewSession(folder: root)
        model.composer.quote("for this one", for: typedIn)
        let sending = Task { await model.sendTyped("Hello", in: typedIn) }
        model.select(other)
        await sending.value
        #expect(model.selectedSessionID == other && launcher.sessions == [typedIn])
        #expect(launcher.prompts(typedIn).contains { $0.contains("for this one") && $0.contains("Hello") })
        #expect(model.composer.quotes(of: other) == ["for the other"] && model.composer.quotes(of: typedIn).isEmpty)
        await model.services.pool.shutdownAll()
    }
}
