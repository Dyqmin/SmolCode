import Foundation
import Testing
@testable import Git

/// The Files panel's Git list and a file's hunks (ADR 0145), in throwaway repos in the temp folder.
struct GitChangesTests {
    private func repo(commit: Bool = true) async throws -> (URL, GitRepo) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "GitChangesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appending(path: "src"), withIntermediateDirectories: true)
        try await git(dir, "init", "-q", "-b", "main")
        try write(dir, "src/a.ts", "one\ntwo\nthree\nfour\n")
        try write(dir, "src/gone.ts", "x\ny\n")
        try write(dir, "top.md", "top\n")
        if commit {
            try await git(dir, "add", ".")
            try await git(dir, "commit", "-qm", "base")
        }
        return (dir, try #require(GitRepo.find(containing: dir)))
    }

    private func write(_ dir: URL, _ path: String, _ text: String) throws {
        try Data(text.utf8).write(to: dir.appending(path: path))
    }

    private func git(_ dir: URL, _ args: String...) async throws {
        _ = try await GitRepo.run(in: dir, ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args)
    }

    @Test func listsTrackedChangesWithCountsAndUntrackedFiles() async throws {
        let (dir, repo) = try await repo()
        try write(dir, "src/a.ts", "one\nTWO\nthree\nfour\nfive\n")
        try FileManager.default.removeItem(at: dir.appending(path: "src/gone.ts"))
        try write(dir, "src/staged.ts", "s\n")
        try await git(dir, "add", "src/staged.ts")
        try write(dir, "src/new file*.ts", "n\n")
        try write(dir, "src/b.bin", "\u{0}\u{1}")
        try write(dir, ".gitignore", "*.bin\n")

        let changes = try await repo.changes(in: dir)
        #expect(changes.tracked == [
            GitChange(path: "src/a.ts", kind: .modified, added: 2, removed: 1),
            GitChange(path: "src/gone.ts", kind: .deleted, added: 0, removed: 2),
            GitChange(path: "src/staged.ts", kind: .added, added: 1, removed: 0),
        ])
        #expect(changes.untracked == [".gitignore", "src/new file*.ts"])

        // From a subfolder: only what's in it, relative to it.
        let sub = try await repo.changes(in: dir.appending(path: "src"))
        #expect(sub.tracked.map(\.path) == ["a.ts", "gone.ts", "staged.ts"])
        #expect(sub.untracked == ["new file*.ts"])
    }

    @Test func beforeTheFirstCommitEverythingStagedIsAdded() async throws {
        let (dir, repo) = try await repo(commit: false)
        try await git(dir, "add", "top.md")
        let changes = try await repo.changes(in: dir)
        #expect(changes.tracked == [GitChange(path: "top.md", kind: .added, added: 1, removed: 0)])
        #expect(changes.untracked == ["src/a.ts", "src/gone.ts"])
        #expect(try await repo.hunks(of: "top.md", in: dir) == [DiffHunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 1, removed: [])])
    }

    @Test func hunksOfAFile() async throws {
        let (dir, repo) = try await repo()
        // Line 2 changed, line 4 removed, a line added at the end.
        try write(dir, "src/a.ts", "one\nTWO\nthree\nfive\n")
        let hunks = try await repo.hunks(of: "src/a.ts", in: dir)
        #expect(hunks == [
            DiffHunk(oldStart: 2, oldCount: 1, newStart: 2, newCount: 1, removed: ["two"]),
            DiffHunk(oldStart: 4, oldCount: 1, newStart: 4, newCount: 1, removed: ["four"]),
        ])
        try write(dir, "src/a.ts", "zero\none\nthree\nfour\n")
        #expect(try await repo.hunks(of: "a.ts", in: dir.appending(path: "src")) == [
            DiffHunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 1, removed: []),
            DiffHunk(oldStart: 2, oldCount: 1, newStart: 2, newCount: 0, removed: ["two"]),
        ])
        #expect(try await repo.hunks(of: "top.md", in: dir).isEmpty)
    }

    @Test func parsesHeadersWithoutCountsAndCRLF() {
        let output = """
            diff --git a/x b/x
            --- a/x
            +++ b/x
            @@ -3 +3 @@ func f() {
            -old\r
            +new\r
            @@ -9,2 +8,0 @@
            --- not a header
            -last
            \\ No newline at end of file

            """
        #expect(GitRepo.parseHunks(Data(output.utf8)) == [
            DiffHunk(oldStart: 3, oldCount: 1, newStart: 3, newCount: 1, removed: ["old"]),
            DiffHunk(oldStart: 9, oldCount: 2, newStart: 8, newCount: 0, removed: ["-- not a header", "last"]),
        ])
    }
}
