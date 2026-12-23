import AppKit
import SwiftUI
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

    /// `npm ci` rewriting node_modules mustn't list the folder again; a change anywhere else, `.git` included, does.
    @Test func changesOnlyInSkippedFoldersAreIgnored() {
        let root = URL(fileURLWithPath: "/repo")
        let modules = [root.appending(path: "node_modules/a/lib"), root.appending(path: "libs/x/node_modules/b")]
        #expect(FilesModel.onlyInSkippedFolders(modules, of: root))
        #expect(!FilesModel.onlyInSkippedFolders(modules + [root.appending(path: "src")], of: root))
        #expect(!FilesModel.onlyInSkippedFolders([root.appending(path: ".git")], of: root))
        #expect(!FilesModel.onlyInSkippedFolders([root], of: root))
        #expect(!FilesModel.onlyInSkippedFolders([], of: root))
    }

    @Test func listsOpensAndRestores() async throws {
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

        // Closing the panel lets the data go; opening it again brings the tab back.
        files.expanded = ["src"]
        files.detach()
        #expect(files.tabs.isEmpty && files.tree == nil)
        files.attach(folder)
        #expect(files.tabs.map(\.path) == ["src/main.swift"] && files.selected == .init(path: "src/main.swift"))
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
        // The watcher may be listing already: `reload` then returns at once, and the marks come with a later listing.
        await files.reload()
        try await eventually { files.mark("a.ts") == .modified }
        #expect(files.generation == generation && files.marksGeneration > 0)

        try write("c.ts", "c\n")
        await files.reload()
        try await eventually { files.mark("c.ts") == .added }
        #expect(files.generation == generation + 1)
        files.detach()
    }

    /// The Git list (ADR 0145): git's changes with counts, untracked files counted when asked, and a file opened from
    /// it shows its diff, scrolled to the first change; the tree shows files plain.
    @Test func gitListOpensAFileAtItsFirstChange() async throws {
        try write("a.ts", (1...40).map { "line \($0)\n" }.joined())
        defer { try? FileManager.default.removeItem(at: folder) }
        for args in [["init", "-q"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-qm", "x"]] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", folder.path] + args
            try p.run()
            p.waitUntilExit()
        }
        try write("a.ts", (1...40).map { $0 == 30 ? "changed\n" : "line \($0)\n" }.joined())
        try write("new.ts", "1\n2\n3")
        let files = FilesModel(kind: .changes)
        files.attach(folder)
        files.mode = .git
        try await eventually { if case .loaded = files.git { true } else { false } }
        #expect(files.git == .loaded(tracked: [.init(path: "a.ts", kind: .modified, added: 1, removed: 1)], untracked: ["new.ts"]))
        files.countLines(["new.ts"])
        try await eventually { files.lineCounts["new.ts"] == 3 }
        // Counted again once it changes (its date tells), and again after the panel closes and opens.
        try write("new.ts", "1\n2\n3\n4\n")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)],
                                              ofItemAtPath: folder.appending(path: "new.ts").path)
        files.countLines(["new.ts"])
        try await eventually { files.lineCounts["new.ts"] == 4 }
        files.detach()
        files.attach(folder)
        try await eventually { if case .loaded = files.git { true } else { false } }
        files.countLines(["new.ts"])
        try await eventually { files.lineCounts["new.ts"] == 4 }

        files.openChange("a.ts")
        try await eventually { files.selectedFile.flatMap(files.diff(for:)) != nil }
        let diff = try #require(files.selectedFile.flatMap(files.diff(for:)))
        #expect(Array(diff.added) == [29] && diff.removed == [29: ["line 30"]])
        #expect(files.reveal?.tab.path == "a.ts" && files.reveal?.line == 30)
        // One change: Next comes back to it.
        let token = files.reveal?.token ?? 0
        files.showChange(1)
        #expect(files.reveal?.line == 30 && files.reveal?.token == token + 1)

        // Folded (ADR 0145): the change with three lines either side; a fold's lines show when asked for.
        let tab = try #require(files.selectedFile)
        #expect(files.folds(for: tab)?.shown == [26..<33])
        files.expand(tab.id, 20..<26)
        #expect(files.selectedFile.flatMap { files.folds(for: $0) }?.shown == [20..<33])
        files.wholeFile = true
        #expect(files.selectedFile.flatMap { files.folds(for: $0) } == nil)
        files.wholeFile = false

        files.openChange("new.ts")
        try await eventually { files.selectedFile.flatMap(files.diff(for:))?.addedCount == 4 }
        // A diff keeps what it compares with when the list switches; the same file from the other list is a tab of its own.
        files.mode = .session
        #expect(files.selectedFile.flatMap(files.diff(for:))?.addedCount == 4)
        files.openChange("new.ts")
        #expect(files.tabs.map(\.id) == [.init(path: "a.ts", mode: .git), .init(path: "new.ts", mode: .git), .init(path: "new.ts", mode: .session)])
        // Open File goes to the lines that were in view.
        files.select(.init(path: "a.ts", mode: .git))
        files.visibleLines = ("a.ts", 20...40)
        #expect(files.middleLine == 30)
        #expect(files.tree == nil)  // Changes doesn't list the folder
        files.detach()
    }

    /// The Git list's rows: each changed file's name with its counts (its path as the tooltip), the untracked files
    /// folded under one row that counts them, and their lines once that row opens.
    @Test func gitListRowsShowTheirCounts() async throws {
        try write("src/a.ts", "1\n2\n3\n")
        try write("gone.md", "x\n")
        defer { try? FileManager.default.removeItem(at: folder) }
        for args in [["init", "-q"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-qm", "x"]] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", folder.path] + args
            try p.run()
            p.waitUntilExit()
        }
        try write("src/a.ts", "1\nTWO\n3\n4\n")
        try FileManager.default.removeItem(at: folder.appending(path: "gone.md"))
        for i in 0..<30 { try write("cache/c\(i).json", "{}\n{}\n") }
        let files = FilesModel(kind: .changes)
        files.attach(folder)
        files.mode = .git
        try await eventually { if case .loaded = files.git { true } else { false } }
        files.untrackedExpanded = true

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: FileOutline(files: files).frame(width: 300, height: 400).background(Color(white: 0.12)))
        window.orderFrontRegardless()
        defer { window.close(); files.detach() }
        func labels() -> [String] {
            var found: [String] = []
            func walk(_ view: NSView) {
                if let cell = view as? FileCell, let label = cell.accessibilityLabel() { found.append(label + (cell.toolTip.map { " @ " + $0 } ?? "")) }
                view.subviews.forEach(walk)
            }
            walk(window.contentView!)
            return found
        }
        try await eventually { window.displayIfNeeded(); return labels().contains { $0.hasPrefix("c0.json, untracked, 2 added") } }
        let shown = labels()
        // The deleted file's name keeps its strikethrough (the table resets a cell's `textField`; the name isn't it).
        func name(_ text: String, in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.stringValue == text { return field }
            return view.subviews.lazy.compactMap { name(text, in: $0) }.first
        }
        let deleted = try #require(name("gone.md", in: window.contentView!))
        #expect(deleted.attributedStringValue.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) as? Int == 1)
        #expect(shown.prefix(3) == ["gone.md, deleted, 0 added, 1 removed @ gone.md", "a.ts, 2 added, 1 removed @ src/a.ts",
                                    "Unversioned Files, 30 files @ Files git doesn't track yet (not ignored)"])
        if let folder = ProcessInfo.processInfo.environment["LINE_CHANGES_PNG"], let view = window.contentView,
           let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appending(path: "list.png"))
        }
    }

    @Test func tabsAreCappedOldestFirst() throws {
        try write("a.txt", "a")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = FilesModel()
        files.attach(folder)
        for i in 0...FilesModel.maxTabs { files.open("f\(i).txt") }
        #expect(files.tabs.count == FilesModel.maxTabs)
        #expect(files.tabs.first?.path == "f1.txt" && files.selected?.path == "f\(FilesModel.maxTabs).txt")
        files.close(files.selected!)
        #expect(files.selected?.path == "f\(FilesModel.maxTabs - 1).txt")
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
        #expect(files.selected?.path == "b.swift")
        #expect(files.tabs.first { $0.path == "a.swift" }?.content == nil)
        files.select(.init(path: "a.swift"))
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
        files.select(.init(path: "a.swift"))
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

    /// Hidden, Changes runs no git; it catches up when it shows. Files has its own data: closing one keeps the other's.
    @Test func hiddenChangesCatchUp() async throws {
        try write("a.ts", "a\n")
        defer { try? FileManager.default.removeItem(at: folder) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", folder.path, "init", "-q"]
        try p.run()
        p.waitUntilExit()
        let files = FilesModel(), changes = FilesModel(kind: .changes)
        files.attach(folder)
        files.open("a.ts")
        changes.showing = false
        changes.attach(folder)
        changes.mode = .git
        #expect(changes.git == .idle)
        changes.showing = true
        try await eventually { changes.git == .loaded(tracked: [], untracked: ["a.ts"]) }
        changes.detach()
        #expect(files.folder == folder && files.selected == .init(path: "a.ts"))
        files.detach()
    }
}
