import AppCore
import Diagnostics
import Foundation
import SessionIndex
import XCTest
@testable import AppUI

/// The memory budget (docs/product/principles.md) and how the tests apply it.
///
/// Method: the caps are absolute app footprints, measured on top of an empty window that settles at 29 MB.
/// An XCTest host has its own, different baseline (XCTest, every test module linked, no window), so the
/// tests compare **deltas**: settle (wait for background work, `malloc_zone_pressure_relief`), read
/// `phys_footprint` before the scenario, run it, settle again, and require the growth to fit the cap minus
/// the app baseline. The absolute host footprint is logged alongside. SwiftUI view state is not part of the
/// delta (the tests drive `AppModel`, not a window); the real app numbers come from `footprint -p`.
///
/// - **Absolute scenarios** (launch, huge transcript) run in a **fresh child process** (`MemoryScenarioHost`,
///   the same test bundle under `xctest`). The first use of SQLite, GRDB, JSON decoding and Swift runtime
///   metadata costs memory once per process, and malloc keeps freed pages for reuse: measured in a process
///   that already ran other tests, opening a 50 MB transcript "costs" 1 MB. The child's baseline is XCTest
///   with the bundle loaded and nothing of ours touched, the closest analogue of the empty window.
/// - **Leak checks** (repeat growth after a warm-up) run in-process: that's what they're about.
/// - `measure(metrics: [XCTMemoryMetric()])` blocks repeat a step in the warmed test process; XCTest prints
///   their physical and peak numbers. No baseline is set, so they report but never fail.
enum Budget {
    static let appBaselineMB = 29.0
    static let launchCapMB = 40.0
    static let normalUseCapMB = 80.0
    static let leakGrowthMB = 5.0

    static var launchDeltaMB: Double { launchCapMB - appBaselineMB }
    static var normalUseDeltaMB: Double { normalUseCapMB - appBaselineMB }
}

/// Synthetic data, generated once per test run by `scripts/make-fixtures` into a temp dir (never committed,
/// never under `~/.claude`): 150 small Sessions over six repos plus one ~50 MB transcript.
enum MemoryFixtures {
    static let sessionCount = 150

    struct Data: Sendable, Codable {
        let root: URL
        let projects: URL
        let largeID: SessionID
        let largeSize: Int64
        let smallIDs: [SessionID]
    }

    nonisolated(unsafe) private static var cached: Data?
    private static let lock = NSLock()

    static func data() throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let root = FileManager.default.temporaryDirectory.appending(path: "MemoryTests-\(UUID().uuidString)")
        let projects = root.appending(path: "projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        try makeFixtures(["--projects", projects.path, String(sessionCount)])

        // The large transcript goes into its cwd's project folder, named by its Session ID like the CLI does.
        let scratch = root.appending(path: "large.jsonl")
        try makeFixtures(["--large", scratch.path])
        let head = try FileHandle(forReadingFrom: scratch)
        let firstLine = String(decoding: try head.read(upToCount: 4096) ?? .init(), as: UTF8.self).prefix { $0 != "\n" }
        try head.close()
        let object = try JSONSerialization.jsonObject(with: Foundation.Data(firstLine.utf8)) as? [String: Any]
        let sid = try XCTUnwrap(object?["sessionId"] as? String)
        let folder = projects.appending(path: "-Users-test-code-repo-a")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let large = folder.appending(path: "\(sid).jsonl")
        try FileManager.default.moveItem(at: scratch, to: large)
        let size = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: large.path)[.size] as? Int64)

        let enumerator = FileManager.default.enumerator(at: projects, includingPropertiesForKeys: nil)
        let small = (enumerator?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "jsonl" && $0 != large }
            .map { SessionID($0.deletingPathExtension().lastPathComponent) }
            .sorted { $0.rawValue < $1.rawValue }
        let data = Data(root: root, projects: projects, largeID: SessionID(sid), largeSize: size, smallIDs: small)
        cached = data
        return data
    }

    static func cleanUp() {
        lock.lock()
        defer { lock.unlock() }
        if let cached { try? FileManager.default.removeItem(at: cached.root) }
        cached = nil
    }

    private static func makeFixtures(_ arguments: [String]) throws {
        // Tests/MemoryTests/<file> → repo root (five levels up).
        var script = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { script.deleteLastPathComponent() }
        script.append(path: "scripts/make-fixtures")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", script.path] + arguments
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw NSError(domain: "make-fixtures", code: Int(p.terminationStatus))
        }
    }

    /// The Workspaces a returning user has: two with two repos each, one with the large transcript's repo.
    static let workspaces: [(String, [String])] = [
        ("Many A", ["/Users/test/code/many-0", "/Users/test/code/many-1"]),
        ("Many B", ["/Users/test/code/many-2", "/Users/test/code/many-3"]),
        ("Large", ["/Users/test/code/repo-a", "/Users/test/code/many-4"]),
    ]
}

/// One app "install": its own support folder (index database, Layouts) in a temp dir.
@MainActor
struct AppInstall {
    let paths: AppPaths

    init(_ data: MemoryFixtures.Data, support: URL? = nil) throws {
        let support = support ?? data.root.appending(path: "support-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        paths = AppPaths(claudeProjects: data.projects, support: support)
    }

    /// A previous run of the app: cold index, idle metadata pass, Workspaces created. The store is closed
    /// afterwards, so the next `launch()` is a warm launch (stats only).
    func previousRun() async throws {
        let store = try SessionIndexStore(path: paths.indexDatabase.path)
        let indexer = SessionIndexer(store: store, projectsRoot: paths.claudeProjects)
        _ = try await indexer.scan()
        _ = try await indexer.consumeDirty()
        for (name, repos) in MemoryFixtures.workspaces { try store.createWorkspace(name: name, repos: repos) }
        try store.importEveryFolderSession()
    }

    /// What `AppModel.start()` does for the index and the sidebar, without its process audit and watchers.
    ///
    /// `start()` isn't called: its launch audit kills *every* process on the machine carrying the Marker,
    /// which would include a running copy of the app's `claude` processes.
    func launch() async throws -> AppModel {
        let model = try AppModel(paths: paths)
        await model.indexInBackground()
        let first = try XCTUnwrap(try model.store.workspaces().first?.id)
        model.switchWorkspace(first)
        try await until { model.sidebar.workspaceId == first && !model.sidebar.sections.isEmpty }
        return model
    }
}

struct Timeout: Error {}

/// Polls `condition` on the main actor every 10 ms.
@MainActor
func until(_ timeout: Duration = .seconds(20), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { throw Timeout() }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// Lets background tasks finish, then reads the settled footprint in MB.
@MainActor
func settledMB(wait: Duration = .milliseconds(300)) async -> Double {
    try? await Task.sleep(for: wait)
    return MemoryFootprint.megabytes(MemoryFootprint.settled() ?? 0)
}

@MainActor
extension AppModel {
    /// Opens a Session and waits until its outline is fully read; decodes the bottom `visible` rows (what
    /// the table view decodes for a window scrolled to the end) and waits for the catch-up card.
    func open(_ id: SessionID, size: Int64? = nil, visible: Int = 40) async throws {
        select(id)
        let t = try XCTUnwrap(transcript)
        let end = try size ?? (store.session(id)?.size ?? 0)
        try await until { Int64(t.readOffset) >= end && !t.rows.isEmpty }
        for row in t.rows.suffix(visible) { _ = t.content(for: row) }
        try? await until(.seconds(5)) { catchUp != nil }
    }
}

extension XCTestCase {
    /// Runs an async body on the main actor from a synchronous test (needed inside `measure` blocks),
    /// spinning the run loop until it finishes.
    @MainActor
    func runMain(timeout: TimeInterval = 60, _ body: @escaping @MainActor () async throws -> Void) {
        let done = expectation(description: "async body")
        final class Box: @unchecked Sendable { var error: (any Error)? }
        let box = Box()
        Task { @MainActor in
            do { try await body() } catch { box.error = error }
            done.fulfill()
        }
        wait(for: [done], timeout: timeout)
        if let error = box.error { XCTFail("\(error)") }
    }
}

/// A synthetic transcript with many `Edit` calls on TypeScript files (the diff view and highlighting,
/// M2 step 33). Written to a temp folder; no real data.
enum EditHeavyTranscript {
    static func snippet(_ i: Int, changed: Bool) -> String {
        (0..<15).map { line in
            line == 7 && changed
                ? "  const total\(i) = items.reduce((sum, item) => sum + item.price * item.qty, 0) // changed"
                : "  const value\(i)_\(line): string = `item ${\(line)}` + \"suffix\"; // line \(line)"
        }.joined(separator: "\n")
    }

    /// Returns the file's URL. `count` edits, each with its tool result.
    static func write(count: Int) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "edits-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "edits.jsonl")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        // Streamed line by line: building the whole file in memory would itself show up in the footprint.
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        func line(_ obj: [String: Any]) throws {
            try autoreleasepool {
                try handle.write(contentsOf: try JSONSerialization.data(withJSONObject: obj) + Data("\n".utf8))
            }
        }
        for i in 0..<count {
            let toolID = "toolu_\(i)"
            try line(["type": "assistant", "uuid": "a\(i)", "sessionId": "s", "isSidechain": false,
                      "message": ["id": "msg_\(i)", "role": "assistant", "model": "claude-sonnet-5-5",
                                  "content": [["type": "tool_use", "id": toolID, "name": "Edit",
                                               "input": ["file_path": "/repo/src/file\(i % 40).ts",
                                                         "old_string": snippet(i, changed: false),
                                                         "new_string": snippet(i, changed: true)]]]]])
            try line(["type": "user", "uuid": "u\(i)", "sessionId": "s", "isSidechain": false,
                      "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": toolID,
                                                               "content": "The file has been updated."]]]])
        }
        return url
    }
}

extension SessionIndexStore {
    /// A user who imported every Session of each repo Section's folder (ADR 0049: nothing is assigned by
    /// folder any more), so the sidebar is as full as before.
    func importEveryFolderSession() throws {
        for ws in try workspaces() {
            for section in try sections(of: ws.id!) where section.repoPath != nil {
                let ids = try db.read { try String.fetchAll($0, sql: "SELECT id FROM session WHERE isRun = 0 AND (cwd = ? OR cwd LIKE ? || '/%')",
                                                            arguments: [section.repoPath, section.repoPath]) }
                for id in ids { try moveSession(SessionID(id), toSection: section.id!) }
            }
        }
    }
}
