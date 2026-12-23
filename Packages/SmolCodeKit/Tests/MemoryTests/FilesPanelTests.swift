import AppKit
import Diagnostics
import Files
import Foundation
import Highlighting
import SwiftUI
import XCTest
@testable import AppUI

/// The Files panel (ADR 0112) on a large repo: memory and the tree's speed. Quick (no Session fixtures):
///
///     swift test --filter FilesPanelTests
///
/// The repo is synthetic, made once per run in a temp folder: a git repo with 50,000 committed files in 5,520
/// folders and 8 TypeScript files of ~900 KB, then 20 files changed and 10 added. Memory runs in a fresh child process (see `Budget`), the tree's speed in this one, with the
/// real `FileOutline` and `CodeTextView` in a window.
@MainActor
final class FilesPanelTests: XCTestCase {
    /// 20 × 25 × 10 folders, 10 files in each leaf folder.
    static let shape = (top: 20, mid: 25, leaf: 10, files: 10)
    static var fileCount: Int { shape.top * shape.mid * shape.leaf * shape.files }
    static var folderCount: Int { shape.top + shape.top * shape.mid + shape.top * shape.mid * shape.leaf }
    static let bigFiles = (0..<FilesModel.maxTabs).map { "big/file\($0).ts" }
    static let newFiles = 10

    nonisolated(unsafe) private static var repo: URL?

    static func makeRepo() throws -> URL {
        if let repo { return repo }
        let root = FileManager.default.temporaryDirectory.appending(path: "FilesPanel-\(UUID().uuidString)")
        let fm = FileManager.default
        for t in 0..<shape.top {
            for m in 0..<shape.mid {
                for l in 0..<shape.leaf {
                    let dir = root.appending(path: "pkg\(t)/module\(m)/part\(l)")
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    for f in 0..<shape.files {
                        fm.createFile(atPath: dir.appending(path: "source\(f).swift").path, contents: Data("let x = \(f)\n".utf8))
                    }
                }
            }
        }
        try fm.createDirectory(at: root.appending(path: "big"), withIntermediateDirectories: true)
        let line = "export const value: string = `item ${index}` + \"suffix\"; // a typical line of code\n"
        let text = String(repeating: line, count: 900_000 / line.utf8.count)
        for path in bigFiles { try Data(text.utf8).write(to: root.appending(path: path)) }
        func git(_ args: String...) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", root.path, "-c", "user.name=Test", "-c", "user.email=test@example.com"] + args
            p.standardOutput = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
        }
        try git("init", "-q")
        try git("add", "-A")
        try git("commit", "-q", "-m", "fixture")
        // A few changes, as in a repo being worked on: 20 modified files and 10 new ones.
        for i in 0..<20 {
            fm.createFile(atPath: root.appending(path: "pkg\(i)/module0/part0/source0.swift").path, contents: Data("let y = 1\n".utf8))
        }
        for i in 0..<newFiles { fm.createFile(atPath: root.appending(path: "pkg\(i)/module1/part0/new\(i).swift").path, contents: Data()) }
        repo = root
        return root
    }

    override class func tearDown() {
        if let repo { try? FileManager.default.removeItem(at: repo) }
        repo = nil
        super.tearDown()
    }

    // MARK: Memory

    /// Opening the panel on the repo, filtering, expanding every folder and scrolling through all of it, 8 big
    /// highlighted tabs, then closing the panel (and two more rounds). Cap: "Normal use" for the listing and the
    /// tree; the tabs are reported; closing gives the live heap back.
    func testMemoryOfFilesPanelOnLargeRepo() throws {
        let repo = try Self.makeRepo()
        let out = repo.deletingLastPathComponent().appending(path: "files-result-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        var env = ProcessInfo.processInfo.environment
        env["FILES_PANEL_CHILD"] = repo.path
        env["FILES_PANEL_OUT"] = out.path
        let p = Process()
        p.executableURL = try XCTUnwrap(Bundle.main.executableURL)
        p.arguments = ["-XCTest", "MemoryTests.FilesPanelTests/testChild", Bundle(for: Self.self).bundlePath]
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "child")
        let r = try JSONDecoder().decode(ScenarioResult.self, from: Data(contentsOf: out))
        print("MEMORY files-panel (child process): \(r.line()) MB")
        XCTAssertEqual(r.notes["rows"], Double(Self.fileCount + Self.folderCount + 1 + Self.bigFiles.count + Self.newFiles))
        // The panel itself: the first folder, plus every folder expanded and scrolled through. The window's own
        // one-time cost (SwiftUI and AppKit, ~15 MB) is left out: the app already has a window.
        let panel = (r.mb("listed") - r.baselineMB) + (r.mb("expanded-all") - r.mb("window"))
        XCTAssertLessThanOrEqual(panel, Budget.normalUseDeltaMB, "files panel, everything expanded: +\(panel) MB (cap \(Budget.normalUseDeltaMB) MB)")
        // 8 tabs of ~900 KB, the largest files the viewer shows: reported, not capped (ADR 0112, Memory).
        print(String(format: "MEMORY files-panel 8 largest tabs: +%.1f MB footprint, +%.1f MB heap, %.0f spans",
                     r.mb("tabs") - r.mb("expanded-all"), (r.notes["heap-tabs"] ?? 0) - (r.notes["heap-expanded-all"] ?? 0),
                     r.notes["spans"] ?? 0))
        // Closing lets the data go: live heap back to the window's, plus TypeScript's grammar (kept, ADR 0111).
        let heapLeft = (r.notes["heap-closed"] ?? .nan) - (r.notes["heap-window"] ?? .nan)
        XCTAssertLessThanOrEqual(heapLeft, 6 + Budget.leakGrowthMB, "closing the panel kept \(heapLeft) MB of heap")
        // Later rounds don't add up (the first reopen pays one-time costs, as in the other leak checks). The
        // footprint after closing stays above the heap: freed pages malloc keeps for reuse.
        let heapGrowth = (r.notes["heap-closed-2"] ?? .nan) - (r.notes["heap-closed-1"] ?? .nan)
        XCTAssertLessThanOrEqual(heapGrowth, Budget.leakGrowthMB, "another open-close round kept \(heapGrowth) MB of heap")
    }

    func testChild() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["FILES_PANEL_CHILD"], let out = env["FILES_PANEL_OUT"] else {
            throw XCTSkip("child of testMemoryOfFilesPanelOnLargeRepo")
        }
        let repo = URL(fileURLWithPath: path)
        var result = ScenarioResult()
        let started = ContinuousClock.now
        func phase(_ name: String) async {
            let t = ContinuousClock.now - started
            result.notes["s-" + name] = Double(t.components.seconds) + Double(t.components.attoseconds) / 1e18
            result.phases.append(.init(name: name, mb: await settledMB()))
            result.notes["heap-" + name] = MemoryFootprint.megabytes(MemoryFootprint.mallocInUse())
            result.notes["peak-" + name] = MemoryFootprint.megabytes(MemoryFootprint.peak() ?? 0)
            // FILES_PANEL_VMMAP=<dir>: a `vmmap --summary` of this process per phase, to see where memory sits.
            if let dir = env["FILES_PANEL_VMMAP"] {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/vmmap")
                p.arguments = ["--summary", String(getpid())]
                FileManager.default.createFile(atPath: dir + "/\(result.phases.count)-\(name).txt", contents: nil)
                p.standardOutput = FileHandle(forWritingAtPath: dir + "/\(result.phases.count)-\(name).txt")
                p.standardError = FileHandle.nullDevice
                try? p.run()
                p.waitUntilExit()
            }
            // FILES_PANEL_HEAP=<dir>: `heap` (live objects by class) per phase.
            if let dir = env["FILES_PANEL_HEAP"] {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/heap")
                p.arguments = [String(getpid())]
                FileManager.default.createFile(atPath: dir + "/\(result.phases.count)-\(name).txt", contents: nil)
                p.standardOutput = FileHandle(forWritingAtPath: dir + "/\(result.phases.count)-\(name).txt")
                p.standardError = FileHandle.nullDevice
                try? p.run()
                p.waitUntilExit()
            }
        }
        runMain(timeout: 300) {
            await phase("baseline")
            let files = FilesModel()
            files.attach(repo)
            try await until(.seconds(60)) { files.loadedChildren(of: "") != nil }
            await phase("listed")

            var host: Host? = Host(files)
            await phase("window")
            host!.expandAll()
            result.notes["rows"] = Double(host!.outline.numberOfRows)
            await phase("expanded")
            host!.scrollThrough()
            await phase("expanded-all")

            // One at a time, as a person opens files: a tab left before its highlight runs drops it.
            for path in Self.bigFiles {
                files.open(path)
                try await until(.seconds(60)) { files.selectedFile?.spans != nil }
            }
            result.notes["spans"] = Double(files.tabs.reduce(0) { $0 + ($1.spans?.count ?? 0) })
            await phase("tabs-loaded")
            for path in Self.bigFiles { files.select(.init(path: path)); host!.show() }
            await phase("tabs")

            files.detach()
            await phase("detached")
            host!.close()
            host = nil
            await phase("closed")

            // Twice more: what stays after closing is malloc's to reuse, so later rounds mustn't add to it.
            for round in 1...2 {
                files.attach(repo)
                try await until(.seconds(60)) { files.loadedChildren(of: "") != nil }
                for path in Self.bigFiles {
                    files.select(.init(path: path))
                    try await until(.seconds(60)) { files.selectedFile?.spans != nil }
                }
                host = Host(files)
                host!.expandAll()
                for path in Self.bigFiles { files.select(.init(path: path)); host!.show() }
                await phase("reopened-\(round)")
                files.detach()
                host!.close()
                host = nil
                await phase("closed-\(round)")
            }
            result.peakMB = MemoryFootprint.megabytes(MemoryFootprint.peak() ?? 0)
        }
        try JSONEncoder().encode(result).write(to: URL(fileURLWithPath: out))
    }

    // MARK: Speed

    /// Expanding one more folder when nothing else is open vs when every other folder is (55,000 rows), both as
    /// a click does it (`expandItem`) and animated (the disclosure triangle), plus the cost of one SwiftUI update
    /// of the tree (it looks up the open file's row). Prints a table; fails only past generous bounds.
    func testTreeSpeedWithEverythingExpanded() throws {
        let repo = try Self.makeRepo()
        runMain(timeout: 300) {
            // Reading the first folder, as opening the tab does (without the polling below).
            let clock = ContinuousClock()
            let opening = (0..<5).map { _ in clock.measure { _ = FolderReader.read("", in: repo) } }.sorted()[2]
            print("FILES TREE first folder read: \(opening)")
            let files = FilesModel()
            files.attach(repo)
            try await until(.seconds(60)) { files.loadedChildren(of: "") != nil }
            let host = Host(files)
            defer { host.close() }
            var lines: [String] = ["FILES TREE SPEED (\(Self.fileCount) files, \(Self.folderCount) folders; median of 5, ms)"]
            @MainActor func ms(_ body: @MainActor () -> Void) -> Double {
                let start = ContinuousClock.now
                body()
                let d = ContinuousClock.now - start
                return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
            }
            @MainActor func median(_ xs: [Double]) -> Double { xs.sorted()[xs.count / 2] }

            /// Expands then collapses `pkg0/module0` 5 times; each time includes laying out and drawing the window.
            @MainActor func expandCost() -> Double {
                var times: [Double] = []
                for _ in 0..<5 {
                    let node = host.node("pkg0/module0")
                    times.append(ms {
                        host.outline.expandItem(node)
                        host.draw()
                    })
                    host.outline.collapseItem(node)
                    host.draw()
                }
                return median(times)
            }
            /// Animated: the longest main-thread stretch while the animation runs (its worst frame), spinning the
            /// run loop in 1 ms slices for 400 ms after the call.
            @MainActor func animatedWorstFrame() -> Double {
                var worst: [Double] = []
                for _ in 0..<5 {
                    let node = host.node("pkg0/module0")
                    var longest = ms {
                        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; host.outline.animator().expandItem(node) }
                    }
                    let end = Date().addingTimeInterval(0.4)
                    while Date() < end {
                        longest = max(longest, ms { RunLoop.main.run(until: Date().addingTimeInterval(0.001)); host.draw() })
                    }
                    worst.append(longest)
                    host.outline.collapseItem(node)
                    host.draw()
                }
                return median(worst)
            }
            @MainActor func updateCost() -> Double {
                var times: [Double] = []
                for _ in 0..<5 { times.append(ms { host.coordinator.update() }) }
                return median(times)
            }

            host.outline.expandItem(host.node("pkg0"))
            files.open("pkg0/module0/part0/source0.swift")
            host.draw()
            let few = (host.outline.numberOfRows, expandCost(), animatedWorstFrame(), updateCost())

            host.expandAll()
            host.outline.collapseItem(host.node("pkg0/module0"))
            files.open("pkg19/module24/part9/source9.swift")  // the last row: the update's row lookup goes through all
            host.draw()
            let many = (host.outline.numberOfRows, expandCost(), animatedWorstFrame(), updateCost())

            lines.append(String(format: "%-26@ %8@ %8@ %8@ %8@", "" as NSString, "rows" as NSString, "expand" as NSString,
                                "anim max" as NSString, "update" as NSString))
            for (label, r) in [("nothing else expanded", few), ("everything else expanded", many)] {
                lines.append(String(format: "%-26@ %8d %8.1f %8.1f %8.1f", label as NSString, r.0, r.1, r.2, r.3))
            }
            print(lines.joined(separator: "\n"))
            // A frame is 8–16 ms; a click that takes more than ~100 ms feels stuck.
            XCTAssertLessThan(many.1, 100, "expanding a folder with everything expanded")
            XCTAssertLessThan(many.3, 16, "a tree update with everything expanded")
        }
    }

    // MARK: Hosting

    /// The panel's two native views in a window: the tree, and the viewer showing the selected tab.
    @MainActor final class Host {
        let window: NSWindow
        let files: FilesModel
        let outline: NSOutlineView
        let coordinator: FileOutline.Coordinator

        init(_ files: FilesModel) {
            self.files = files
            let root = HStack(spacing: 0) {
                Viewer(files: files).frame(width: 640)
                FileOutline(files: files).frame(width: 260)
            }
            .frame(width: 900, height: 800)
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 800), styleMask: [.titled],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: root)
            window.orderFrontRegardless()
            window.layoutIfNeeded()
            func find(_ view: NSView) -> NSOutlineView? {
                if let o = view as? NSOutlineView { return o }
                for sub in view.subviews { if let o = find(sub) { return o } }
                return nil
            }
            outline = find(window.contentView!)!
            coordinator = outline.delegate as! FileOutline.Coordinator
        }

        func node(_ path: String) -> FileOutline.Node {
            (0..<outline.numberOfRows).lazy.compactMap { self.outline.item(atRow: $0) as? FileOutline.Node }
                .first { $0.entry.path == path }!
        }

        func draw() {
            window.layoutIfNeeded()
            window.displayIfNeeded()
        }

        func show() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            draw()
        }

        func expandAll() {
            autoreleasepool {
                outline.expandItem(nil, expandChildren: true)
                draw()
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.001))
        }

        /// Scrolls from the top to the bottom, drawing every tenth screen and the last (row views are reused, so
        /// visiting more screens wouldn't hold more; drawing all 1,700 takes ~40 s).
        func scrollThrough() {
            let clip = outline.enclosingScrollView!.contentView
            var y: CGFloat = 0
            let last = outline.bounds.height - clip.bounds.height
            while y < outline.bounds.height {
                y = min(y, last)
                // As scrolling does in the app: one event per screen, its autorelease pool drained, the run loop turned.
                autoreleasepool {
                    clip.scroll(to: NSPoint(x: 0, y: y))
                    outline.enclosingScrollView?.reflectScrolledClipView(clip)
                    draw()
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.001))
                if y == last { break }
                y += clip.bounds.height * 10
            }
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    /// The viewer pane's code view for the selected tab (`FilesPanel` needs the whole `AppModel`).
    private struct Viewer: View {
        let files: FilesModel
        var body: some View {
            // Like `FilesPanel`: one code view, also while the tab's text is read again.
            if let file = files.selectedFile {
                CodeTextView(id: file.path, version: file.version,
                             text: { if case .text(let text)? = file.content { text } else { "" } }(),
                             spans: file.content == nil ? nil : file.spans)
            } else {
                Color.clear
            }
        }
    }
}
