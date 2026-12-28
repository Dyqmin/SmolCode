import Foundation
import Testing
@testable import Files
@testable import Git

struct FolderReaderTests {
    /// One folder at a time, folders first in Finder's order; ignored files and empty folders show, git's own don't.
    @Test func readsOneFolder() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "FolderReader-\(UUID().uuidString)")
        let fm = FileManager.default
        for dir in [".git", "src/lib", "empty", "node_modules/x"] {
            try fm.createDirectory(at: root.appending(path: dir), withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: root) }
        for file in [".env", ".DS_Store", "file10.txt", "file2.txt", "src/app.ts", "src/lib/a.ts"] {
            try Data().write(to: root.appending(path: file))
        }
        try fm.createSymbolicLink(at: root.appending(path: "loop"), withDestinationURL: root)
        let entries = try #require(FolderReader.read("", in: root))
        #expect(entries.map(\.name) == ["empty", "node_modules", "src", ".env", "file2.txt", "file10.txt", "loop"])
        #expect(entries.filter(\.isFolder).map(\.name) == ["empty", "node_modules", "src"])
        #expect(FolderReader.read("src", in: root)?.map { $0.path(in: "src") } == ["src/lib", "src/app.ts"])
        #expect(FolderReader.read("empty", in: root) == [])
        #expect(FolderReader.read("missing", in: root) == nil)
    }

    /// Other checkouts of the repository stay out, but a Session in one sees its own files (ADR 0204).
    @Test func worktreesAreLeftOut() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "FolderReader-\(UUID().uuidString)")
        let fm = FileManager.default
        let tree = root.appending(path: ".claude/worktrees/a")
        try fm.createDirectory(at: tree.appending(path: "worktrees"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "worktrees"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: ".claude/skills"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        #expect(FolderReader.read(".claude", in: root)?.map(\.name) == ["skills"])
        #expect(FolderReader.read("", in: root)?.map(\.name) == [".claude", "worktrees"])
        #expect(FolderReader.read("", in: tree)?.map(\.name) == ["worktrees"])

        // The watcher: a change in the worktree is only its own Session's.
        try await Task.sleep(for: .milliseconds(300))
        let outer = Seen(), inner = Seen()
        let a = FolderWatcher(folder: root, latency: 0.1) { outer.add($0) }
        let b = FolderWatcher(folder: tree, latency: 0.1) { inner.add($0) }
        a.start(); b.start()
        defer { a.stop(); b.stop() }
        try await Task.sleep(for: .milliseconds(300))
        try Data().write(to: tree.appending(path: "worktrees/x"))
        for _ in 0..<100 where !inner.paths.contains("worktrees") { try await Task.sleep(for: .milliseconds(50)) }
        try Data().write(to: root.appending(path: "worktrees/y"))
        for _ in 0..<100 where !outer.paths.contains("worktrees") { try await Task.sleep(for: .milliseconds(50)) }
        #expect(inner.paths.contains("worktrees"))
        #expect(outer.paths.contains("worktrees"))
        #expect(!outer.paths.contains { $0.contains(".claude/worktrees/") })
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var all: Set<String> = []
        var paths: Set<String> { lock.withLock { all } }
        func add(_ paths: [String]) { lock.withLock { all.formUnion(paths) } }
    }

    @Test func eventPathsBecomeRelative() {
        let roots = ["/private/tmp/x", "/tmp/x"]
        #expect(FolderWatcher.relative("/private/tmp/x/a/b/", roots: roots) == "a/b")
        #expect(FolderWatcher.relative("/tmp/x/a", roots: roots) == "a")
        // The folder itself, and anything outside it: all of it may have changed.
        #expect(FolderWatcher.relative("/private/tmp/x", roots: roots) == "")
        #expect(FolderWatcher.relative("/private/tmp/xy/a", roots: roots) == "")
    }
}

struct FuzzyMatchTests {
    let paths = ["src/components/Button.tsx", "src/utils/button-helpers.ts", "docs/buttons.md",
                 "Sources/AppUI/TopBar.swift", "Sources/AppUI/TranscriptView.swift"]

    @Test func lettersInOrderMatch() {
        #expect(FuzzyMatch.match("Sources/AppUI/TopBar.swift", query: "tpbr") != nil)
        #expect(FuzzyMatch.match("Sources/AppUI/TopBar.swift", query: "xyz") == nil)
        #expect(FuzzyMatch.filter(paths, query: "  ").isEmpty)
    }

    @Test func fileNameStartsRankFirst() {
        let results = FuzzyMatch.filter(paths, query: "button")
        #expect(results.first?.path == "src/components/Button.tsx")
        #expect(results.count == 3)
    }

    @Test func folderAndNameTogether() {
        let results = FuzzyMatch.filter(paths, query: "appui/trans")
        #expect(results.first?.path == "Sources/AppUI/TranscriptView.swift")
        let r = results[0]
        #expect(r.matched.count == "appui/trans".count && r.matched == r.matched.sorted())
    }

    /// Every letter inside the file name (no folder part left over).
    @Test func wholeQueryInTheName() {
        let r = FuzzyMatch.match("a/b/main.swift", query: "main")
        #expect(r?.matched == [4, 5, 6, 7])
    }
}

struct FileContentTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "FilesTests-\(UUID().uuidString)")

    /// The date must be the text's: an old text under the new date would never be read again.
    @Test func aFileWrittenWhileItsReadIsReadAgain() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "snapshot-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        func write(_ n: Int) {
            try? Data("text \(n)".utf8).write(to: url)
            try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(1_000 * n))], ofItemAtPath: url.path)
        }
        var reads = 0, writes = 1
        /// Written right after each of the first `limit` reads.
        func reading(writesUpTo limit: Int) -> (URL) -> FileContent {
            { url in
                let content = FileContent.read(url)
                reads += 1
                if reads <= limit { writes += 1; write(writes) }
                return content
            }
        }
        write(1)
        #expect(FileContent.snapshot(url, read: reading(writesUpTo: 1)) == .init(content: .text("text 2"), modified: Date(timeIntervalSince1970: 2_000)))
        #expect(reads == 2)

        // One that never holds still: the older date stays with what was read, so the next change on disk reads it again.
        reads = 0
        let restless = FileContent.snapshot(url, read: reading(writesUpTo: .max))
        #expect(reads < 10 && restless.modified != FileContent.modified(url))
        guard case .text(let text) = restless.content, let date = restless.modified else { Issue.record("no text"); return }
        #expect(text == "text \(Int(date.timeIntervalSince1970) / 1_000)")
    }

    @Test func textBinaryAndTooLarge() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = folder.appending(path: "a.txt"), binary = folder.appending(path: "b.bin"), big = folder.appending(path: "c.txt")
        try Data("hello\n".utf8).write(to: text)
        try Data([0x89, 0x50, 0x00, 0x01]).write(to: binary)
        try Data(repeating: 0x61, count: 2_000).write(to: big)
        #expect(FileContent.read(text) == .text("hello\n"))
        #expect(FileContent.read(binary) == .binary)
        #expect(FileContent.read(big, limit: 1_000) == .tooLarge(bytes: 2_000))
        if case .unreadable = FileContent.read(folder.appending(path: "missing")) {} else { Issue.record("missing file read") }
    }
}

struct GitListingTests {
    @Test func statusParsing() {
        let output = " M sub/a.ts\0?? sub/new.ts\0R  sub/to.ts\0sub/from.ts\0 D sub/gone.ts\0M  other/b.ts\0A  sub/added.ts\0"
        let marks = GitRepo.parseStatus(output, prefix: "sub/")
        #expect(marks == ["a.ts": .modified, "new.ts": .added, "to.ts": .modified, "added.ts": .added])
    }

    /// A real repository, asked from a subfolder: marks and ignored files come relative to it.
    @Test func marksAndIgnoredFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "FilesGit-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "sub/out"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func write(_ path: String, _ text: String = "x\n") throws { try Data(text.utf8).write(to: root.appending(path: path)) }
        try write(".gitignore", "*.log\nout/\n")
        try write("sub/kept.ts"); try write("sub/gone.ts"); try write("sub/debug.log"); try write("sub/:odd.log")
        try write("sub/tracked.log"); try write("sub/out/a.js")
        for args in [["init", "-q"], ["add", "."], ["add", "-f", "sub/tracked.log"],
                     ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "x"]] {
            _ = try await GitRepo.run(in: root, args)
        }
        try fm.removeItem(at: root.appending(path: "sub/gone.ts"))
        try write("sub/new.ts")
        try write("sub/kept.ts", "changed\n")

        let sub = root.appending(path: "sub")
        let prefix = try await GitRepo.prefix(of: sub)
        #expect(prefix == "sub/")
        #expect(try await GitRepo.marks(in: sub, prefix: prefix) == ["kept.ts": .modified, "new.ts": .added])
        #expect(try await GitRepo.ignored(["kept.ts", "debug.log", ":odd.log", "tracked.log", "out"], in: sub)
            == ["debug.log", ":odd.log", "out"])
        #expect(try await GitRepo.ignored(["kept.ts"], in: sub) == [])
        #expect(try await GitRepo.matchingIgnoreRules(["kept.ts", "debug.log", "tracked.log"], in: sub) == ["debug.log", "tracked.log"])
        // Far more than a pipe holds, so git answers while it's still being asked.
        let many = (0..<5_000).map { "some/long/enough/folder/file\($0).log" }
        #expect(try await GitRepo.matchingIgnoreRules(many, in: sub).count == many.count)
    }
}
