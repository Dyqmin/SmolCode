import Files
import Foundation
import Testing
@testable import AppUI

/// Reads of an open file that end in another order than they began. Each read waits until the test ends it.
@MainActor
struct FilesModelLoadingTests {
    @MainActor private final class Reads {
        private(set) var started: [(path: String, end: CheckedContinuation<FileContent.Snapshot, Never>)] = []
        func read(_ url: URL) async -> FileContent.Snapshot {
            await withCheckedContinuation { started.append((url.lastPathComponent, $0)) }
        }
        /// The first read asked for is 0.
        func end(_ i: Int, _ text: String, at date: TimeInterval) {
            started[i].end.resume(returning: .init(content: .text(text), modified: Date(timeIntervalSince1970: date)))
        }
    }

    private let folder = FileManager.default.temporaryDirectory.appending(path: "FilesModelLoading-\(UUID().uuidString)")
    private let reads = Reads()
    private let files: FilesModel

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        files = FilesModel(readFile: { [reads] in await reads.read($0) })
        files.attach(folder)
    }

    private func settle(_ done: () -> Bool = { false }) async { for _ in 0..<200 where !done() { await Task.yield() } }
    private func started(_ n: Int) async throws {
        await settle { reads.started.count >= n }
        try #require(reads.started.count == n)
    }

    enum Again: CaseIterable { case leftAndBack, closedAndOpened, detachedAndAttached }

    /// Two reads of `a.txt` under way; the second one's index.
    private func readTwice(_ again: Again) async throws -> Int {
        files.open("a.txt")
        try await started(1)
        switch again {
        case .leftAndBack:
            files.open("b.txt")
            try await started(2)
            files.select(.init(path: "a.txt"))
        case .closedAndOpened:
            files.close(.init(path: "a.txt"))
            files.open("a.txt")
        case .detachedAndAttached:
            files.detach()
            files.attach(folder)
        }
        let second = again == .leftAndBack ? 2 : 1
        try await started(second + 1)
        #expect(reads.started[second].path == "a.txt")
        return second
    }

    private func finish() async {
        files.detach()
        try? FileManager.default.removeItem(at: folder)
    }

    @Test(.timeLimit(.minutes(1)), arguments: Again.allCases) func anOlderReadThatEndsLastIsIgnored(_ again: Again) async throws {
        let second = try await readTwice(again)
        reads.end(second, "new", at: 2)
        await settle { files.selectedFile?.content != nil }
        reads.end(0, "old", at: 1)
        await settle()
        #expect(files.selectedFile?.content == .text("new") && files.selectedFile?.modified == Date(timeIntervalSince1970: 2))
        if again == .leftAndBack { reads.end(1, "b", at: 1) }
        await finish()
    }

    @Test(.timeLimit(.minutes(1)), arguments: Again.allCases) func anOlderReadThatEndsFirstIsIgnoredToo(_ again: Again) async throws {
        let second = try await readTwice(again)
        reads.end(0, "old", at: 1)
        await settle()
        #expect(files.selectedFile?.content == nil)
        reads.end(second, "new", at: 2)
        await settle { files.selectedFile?.content != nil }
        #expect(files.selectedFile?.content == .text("new"))
        if again == .leftAndBack { reads.end(1, "b", at: 1) }
        await finish()
    }

    /// Colours, the code view and the diff tell a tab's texts apart by their version, also when the tab was closed in between.
    @Test(.timeLimit(.minutes(1))) func aTabOpenedAgainDoesntCountItsVersionsAnew() async throws {
        files.open("a.txt")
        try await started(1)
        reads.end(0, "one", at: 1)
        await settle { files.selectedFile?.content != nil }
        let before = try #require(files.selectedFile?.version)
        files.close(.init(path: "a.txt"))
        files.open("a.txt")
        try await started(2)
        reads.end(1, "two", at: 2)
        await settle { files.selectedFile?.content != nil }
        let after = try #require(files.selectedFile?.version)
        #expect(after > before)
        await finish()
    }
}
