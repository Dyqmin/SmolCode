import Foundation
import Testing
@testable import Files
@testable import Git

struct FileTreeTests {
    let tree = FileListing(folder: URL(fileURLWithPath: "/x"), paths: [
        "README.md", "src/app.ts", "src/lib/a.ts", "src/lib/b.ts", "src-gen/x.ts", "src0.txt", "docs/guide.md", "Zeta.txt",
    ], fromGit: true).paths

    @Test func rootListsFoldersFirstInFinderOrder() {
        let entries = FileTree(paths: tree).children(of: "")
        #expect(entries.map(\.name) == ["docs", "src", "src-gen", "README.md", "src0.txt", "Zeta.txt"])
        #expect(entries.filter(\.isFolder).map(\.path) == ["docs", "src", "src-gen"])
    }

    /// "src-gen" and "src0.txt" sort next to "src/" byte-wise; they must not leak into it.
    @Test func aFoldersChildrenAreOnlyItsOwn() {
        let t = FileTree(paths: tree)
        #expect(t.children(of: "src").map(\.name) == ["lib", "app.ts"])
        #expect(t.children(of: "src/lib").map(\.path) == ["src/lib/a.ts", "src/lib/b.ts"])
        #expect(t.children(of: "missing").isEmpty)
        #expect(t.contains("src/lib/b.ts") && !t.contains("src/lib"))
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

    /// A real repository: ignored and deleted files stay out; listing a subfolder gives paths relative to it.
    @Test func listsWhatTheEditorShows() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "FilesGit-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "sub"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func write(_ path: String, _ text: String = "x\n") throws { try Data(text.utf8).write(to: root.appending(path: path)) }
        try write(".gitignore", "*.log\n")
        try write("sub/kept.ts"); try write("sub/gone.ts"); try write("sub/debug.log"); try write("top.md")
        for args in [["init", "-q"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "x"]] {
            _ = try await GitRepo.run(in: root, args)
        }
        try fm.removeItem(at: root.appending(path: "sub/gone.ts"))
        try write("sub/new.ts")
        try write("sub/kept.ts", "changed\n")

        let listing = await FileListing.load(root.appending(path: "sub"))
        #expect(listing.fromGit)
        #expect(listing.paths == ["kept.ts", "new.ts"])
        #expect(listing.marks == ["kept.ts": .modified, "new.ts": .added])
    }

    @Test func walksOutsideGitSkippingVendorFolders() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "FilesWalk-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "node_modules/x"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "a"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data().write(to: root.appending(path: "node_modules/x/i.js"))
        try Data().write(to: root.appending(path: "a/b.txt"))
        let listing = FileListing.walk(root)
        #expect(!listing.fromGit && listing.paths == ["a/b.txt"])
    }
}
