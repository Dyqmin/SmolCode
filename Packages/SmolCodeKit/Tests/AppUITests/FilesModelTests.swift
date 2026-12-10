import Files
import Foundation
import Testing
@testable import AppUI

@MainActor
struct FilesModelTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "FilesModel-\(UUID().uuidString)")

    private func write(_ path: String, _ text: String) throws {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Polls until `condition` holds (the model loads off the main thread).
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(condition())
    }

    @Test func listsOpensFiltersAndRestores() async throws {
        try write("src/main.swift", "let answer = 42\n")
        try write("README.md", "# Hi\n")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = FilesModel()
        files.attach(folder)
        try await eventually { files.tree != nil }
        #expect(files.tree?.children(of: "").map(\.name) == ["src", "README.md"])

        files.open("src/main.swift")
        try await eventually { files.selectedFile?.spans != nil }
        #expect(files.selectedFile?.content == .text("let answer = 42\n"))
        #expect(files.selectedFile?.spans?.contains { $0.name == "number" } == true)

        files.query = "mainsw"
        try await eventually { files.results.first?.path == "src/main.swift" }

        // Closing the panel lets the data go; opening it again brings the tab back.
        files.expanded = ["src"]
        files.detach()
        #expect(files.tabs.isEmpty && files.tree == nil)
        files.attach(folder)
        #expect(files.tabs.map(\.path) == ["src/main.swift"] && files.selected == "src/main.swift")
        #expect(files.expanded == ["src"])
        files.detach()
    }

    /// Editing a file only moves git's marks: the tree stays (no rebuild of every row); a new file lists anew.
    @Test func markChangesKeepTheTree() async throws {
        try write("a.ts", "a\n")
        try write("b.ts", "b\n")
        defer { try? FileManager.default.removeItem(at: folder) }
        for args in [["init", "-q"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "x"]] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", folder.path] + args
            try p.run()
            p.waitUntilExit()
        }
        let files = FilesModel()
        files.attach(folder)
        try await eventually { files.tree != nil }
        let generation = files.generation
        #expect(files.mark("a.ts") == nil)

        try write("a.ts", "changed\n")
        await files.reload()
        #expect(files.mark("a.ts") == .modified)
        #expect(files.generation == generation && files.marksGeneration > 0)

        try write("c.ts", "c\n")
        await files.reload()
        #expect(files.generation == generation + 1 && files.mark("c.ts") == .added)
        files.detach()
    }

    @Test func tabsAreCappedOldestFirst() throws {
        try write("a.txt", "a")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = FilesModel()
        files.attach(folder)
        for i in 0...FilesModel.maxTabs { files.open("f\(i).txt") }
        #expect(files.tabs.count == FilesModel.maxTabs)
        #expect(files.tabs.first?.path == "f1.txt" && files.selected == "f\(FilesModel.maxTabs).txt")
        files.close(files.selected!)
        #expect(files.selected == "f\(FilesModel.maxTabs - 1).txt")
        files.detach()
    }

    /// Tabs restored with the folder load only when selected (memory: an unseen tab holds nothing).
    @Test func restoredTabsLoadWhenSelected() async throws {
        try write("a.swift", "let a = 1\n")
        try write("b.swift", "let b = 2\n")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = FilesModel()
        files.attach(folder)
        files.open("a.swift")
        try await eventually { files.selectedFile?.spans != nil }
        files.open("b.swift")
        try await eventually { files.selectedFile?.spans != nil }
        files.detach()
        files.attach(folder)
        try await eventually { files.selectedFile?.spans != nil }
        #expect(files.selected == "b.swift")
        #expect(files.tabs.first { $0.path == "a.swift" }?.content == nil)
        files.select("a.swift")
        try await eventually { files.selectedFile?.content == .text("let a = 1\n") }
        files.detach()
    }

    /// Leaving a tab lets its text go and keeps its colours; coming back reads the text again, colours kept.
    @Test func leftTabKeepsSpansNotText() async throws {
        try write("a.swift", "let a = 1\n")
        try write("b.swift", "let b = 2\n")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = FilesModel()
        files.attach(folder)
        files.open("a.swift")
        try await eventually { files.selectedFile?.spans != nil }
        let spans = files.selectedFile?.spans
        files.open("b.swift")
        let left = try #require(files.tabs.first { $0.path == "a.swift" })
        #expect(left.content == nil && left.spans == spans)
        files.select("a.swift")
        try await eventually { files.selectedFile?.content == .text("let a = 1\n") }
        #expect(files.selectedFile?.spans == spans)
        files.detach()
    }

    /// An open file that changes on disk loads again (FSEvents on the folder).
    @Test func reloadsAnOpenFileThatChanged() async throws {
        try write("notes.txt", "one")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = FilesModel()
        files.attach(folder)
        files.open("notes.txt")
        try await eventually { files.selectedFile?.content == .text("one") }
        try await Task.sleep(for: .milliseconds(1100))  // a newer modification date than the first write
        try write("notes.txt", "two")
        try await eventually { files.selectedFile?.content == .text("two") }
        files.detach()
    }
}
