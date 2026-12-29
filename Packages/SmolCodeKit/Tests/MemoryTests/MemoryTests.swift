import AppCore
import Darwin
import Diagnostics
import Foundation
import Highlighting
import Processes
import XCTest
@testable import AppUI

/// Memory budget tests (ADR 0012, docs/product/principles.md "Memory budget"). XCTest, not Swift Testing.
/// The method (deltas over the test host's settled footprint) is described on `Budget`. Each test prints a
/// `MEMORY <scenario>:` line with the numbers; `measure` blocks add `XCTMemoryMetric` results.
@MainActor
final class MemoryTests: XCTestCase {
    /// Switching Workspaces writes these to `UserDefaults.standard` (the test runner's domain): restored after.
    private static let defaultsKeys = ["selectedWorkspaceId"]
    private var savedDefaults: [String: Any] = [:]

    override func setUp() async throws {
        for key in Self.defaultsKeys { savedDefaults[key] = UserDefaults.standard.object(forKey: key) }
    }

    override func tearDown() async throws {
        for key in Self.defaultsKeys { UserDefaults.standard.set(savedDefaults[key], forKey: key) }
    }

    override class func tearDown() {
        MemoryFixtures.cleanUp()
        super.tearDown()
    }

    private func measureOptions(_ iterations: Int) -> XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = iterations
        return options
    }

    func testFootprintIsReadable() throws {
        let now = try XCTUnwrap(MemoryFootprint.current())
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(MemoryFootprint.peak()), now)
    }

    // MARK: 1. Launch

    /// Runs a scenario in a child process and logs it.
    private func child(_ name: String, previousRun: Bool, environment: [String: String] = [:]) throws -> ScenarioResult {
        let data = try MemoryFixtures.data()
        let install = try AppInstall(data)
        if previousRun { runMain { try await install.previousRun() } }
        let result = try runScenarioInChild(name, data: data, support: install.paths.support, environment: environment)
        let label = environment.isEmpty ? name : "\(name) \(environment.map { "\($0)=\($1)" }.joined(separator: " "))"
        print("MEMORY \(label) (child process): \(result.line()) MB")
        return result
    }

    /// A warm launch over 150 indexed Sessions in three Workspaces: index opened, warm scan (stats only),
    /// sidebar observed, Marker audit run. Cap: "Launch, nothing open (index loaded)".
    func testLaunchWithIndexLoaded() throws {
        let r = try child("warm-launch", previousRun: true)
        let delta = r.mb("audited") - r.baselineMB
        XCTAssertLessThanOrEqual(delta, Budget.launchDeltaMB,
                                 "warm launch: +\(delta) MB over the child baseline (cap \(Budget.launchDeltaMB) MB = 40 - 29)")

        // Repeated warm launches in this (warmed) process, each over its own previous run.
        let data = try MemoryFixtures.data()
        let options = measureOptions(3)
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: [XCTMemoryMetric()], options: options) {
            runMain {
                let install = try AppInstall(data)
                try await install.previousRun()
                self.startMeasuring()
                let model = try await install.launch()
                self.stopMeasuring()
                withExtendedLifetime(model) {}
            }
        }
    }

    /// The first launch: a cold index of the whole tree (150 Sessions and the ~50 MB transcript).
    /// Once settled it is held to the launch cap too.
    ///
    /// Until 2026-12-28 it overshot by ~28 MB, freed memory in malloc's large cache: the index kept a file's metadata in
    /// one array until the whole file was read (ADR 0012). It streams it now.
    func testColdLaunchSettles() throws {
        let r = try child("cold-launch", previousRun: false)
        let delta = r.mb("launched") - r.baselineMB
        XCTAssertLessThanOrEqual(delta, Budget.launchDeltaMB,
                                 "cold launch: +\(delta) MB over the child baseline (cap \(Budget.launchDeltaMB) MB)")
    }

    /// The same cold launch without malloc's large cache.
    func testColdLaunchWithoutMallocLargeCacheStaysInLaunchCap() throws {
        let r = try child("cold-launch", previousRun: false, environment: ["MallocLargeCache": "0"])
        let delta = r.mb("launched") - r.baselineMB
        XCTAssertLessThanOrEqual(delta, Budget.launchDeltaMB,
                                 "cold launch without large cache: +\(delta) MB over the child baseline (cap \(Budget.launchDeltaMB) MB)")
    }

    // MARK: 2. Huge transcript

    /// Launch, then open the ~50 MB transcript and decode the visible rows. Cap: "Normal use".
    func testHugeTranscriptStaysInNormalUseCap() throws {
        let r = try child("huge-transcript", previousRun: true)
        XCTAssertGreaterThan(r.notes["rows"] ?? 0, 1000)
        let delta = r.mb("opened") - r.baselineMB
        XCTAssertLessThanOrEqual(delta, Budget.normalUseDeltaMB,
                                 "normal use: +\(delta) MB over the child baseline (cap \(Budget.normalUseDeltaMB) MB = 80 - 29)")

        // Re-opening the large transcript in this (warmed) process, closed in between.
        let data = try MemoryFixtures.data()
        var model: AppModel?
        runMain {
            let install = try AppInstall(data)
            try await install.previousRun()
            model = try await install.launch()
        }
        measure(metrics: [XCTMemoryMetric()], options: measureOptions(3)) {
            runMain(timeout: 120) {
                try await model!.open(data.largeID, size: data.largeSize)
                model!.select(nil)
            }
        }
        model = nil
    }

    /// The diff view's data for 2,000 edits plus highlighting of every snippet (giallo, ADR 0111). Cap: "Normal use".
    func testChangesAndHighlightingStayInNormalUseCap() throws {
        let r = try child("changes", previousRun: true)
        XCTAssertEqual(r.notes["files"], 40)
        for phase in ["read", "highlighted"] {
            let delta = r.mb(phase) - r.baselineMB
            XCTAssertLessThanOrEqual(delta, Budget.normalUseDeltaMB,
                                     "changes, \(phase): +\(delta) MB over the child baseline (cap \(Budget.normalUseDeltaMB) MB)")
        }
    }

    // MARK: 3. Leak checks

    /// Highlight the same 100 snippets 20 times; growth ≤ 5 MB (tokens and spans must be released).
    func testHighlightingDoesNotLeak() throws {
        let snippets = (0..<100).map { EditHeavyTranscript.snippet($0, changed: $0 % 2 == 0) }
        runMain {
            // Warm-up: the grammar loads once, and the allocator settles its caches for tokens.
            for _ in 0..<3 { for s in snippets { _ = SyntaxHighlighting.lines(s, language: CodeLanguage("typescript")) } }
            let before = await self.sample()
            for _ in 0..<20 { for s in snippets { _ = SyntaxHighlighting.lines(s, language: CodeLanguage("typescript")) } }
            self.assertNoLeak("highlight-20x", before, await self.sample())
        }
    }

    /// Settled footprint and live malloc bytes. Leak checks hold both to the bound: the footprint is the
    /// budget's unit, but malloc's caches can fill or drain between two samples (by up to ~18 MB seen), which
    /// could hide a leak; live heap bytes can't.
    private struct Sample {
        var footprint: Double
        var heap: Double
    }

    private func sample() async -> Sample {
        let footprint = await settledMB()
        return Sample(footprint: footprint, heap: MemoryFootprint.megabytes(MemoryFootprint.mallocInUse()))
    }

    private func assertNoLeak(_ scenario: String, _ before: Sample, _ after: Sample, extra: KeyValuePairs<String, Double> = [:]) {
        let footprintGrowth = after.footprint - before.footprint
        let heapGrowth = after.heap - before.heap
        var values: [(String, Double)] = [("before", before.footprint), ("after", after.footprint),
                                          ("growth", footprintGrowth), ("heap-growth", heapGrowth),
                                          ("cap", Budget.leakGrowthMB)]
        values += extra.map { ($0.key, $0.value) }
        print("MEMORY \(scenario): " + values.map { String(format: "%@=%.1f", $0.0, $0.1) }.joined(separator: " ") + " MB")
        XCTAssertLessThanOrEqual(footprintGrowth, Budget.leakGrowthMB, "\(scenario): footprint grew \(footprintGrowth) MB")
        XCTAssertLessThanOrEqual(heapGrowth, Budget.leakGrowthMB, "\(scenario): live heap grew \(heapGrowth) MB")
    }

    /// Switch Workspaces 20 times; growth ≤ 5 MB.
    func testWorkspaceSwitchingDoesNotLeak() throws {
        let data = try MemoryFixtures.data()
        var model: AppModel?
        var ids: [Int64] = []
        func switchOnce(_ m: AppModel, _ id: Int64) async throws {
            m.workspaces.switchTo(id)
            try await until { m.workspaces.sidebar.workspaceId == id }
        }
        runMain {
            let install = try AppInstall(data)
            try await install.previousRun()
            let m = try await install.launch()
            model = m
            ids = try m.store.workspaces().compactMap(\.id)
            for id in ids + ids { try await switchOnce(m, id) }  // warm-up
            let before = await self.sample()
            for i in 0..<20 { try await switchOnce(m, ids[(i + 1) % ids.count]) }
            self.assertNoLeak("workspace-switch-20x", before, await self.sample())
        }
        measure(metrics: [XCTMemoryMetric()], options: measureOptions(3)) {
            runMain { for i in 0..<6 { try await switchOnce(model!, ids[i % ids.count]) } }
        }
        model = nil
    }

    /// Open and close 20 transcripts (every fifth one the ~50 MB transcript); growth ≤ 5 MB.
    func testOpeningAndClosingTranscriptsDoesNotLeak() throws {
        let data = try MemoryFixtures.data()
        runMain(timeout: 120) {
            let install = try AppInstall(data)
            try await install.previousRun()
            let m = try await install.launch()
            @MainActor func cycle(_ id: SessionID) async throws {
                try await m.open(id, size: id == data.largeID ? data.largeSize : nil)
                m.select(nil)
            }
            let sequence = (0..<20).map { $0 % 5 == 0 ? data.largeID : data.smallIDs[$0 * 7 % data.smallIDs.count] }
            for id in [data.largeID, data.smallIDs[0], data.largeID] { try await cycle(id) }  // warm-up
            let before = await self.sample()
            for id in sequence { try await cycle(id) }
            self.assertNoLeak("open-close-20x", before, await self.sample())
        }
    }

    /// The transcripts kept for a quick return (ADR 0237), when each is heavy: 20 KB tool results, prompts with images, long Markdown.
    /// What's kept of them is bounded by size, not only by their number.
    func testRecentHeavyTranscriptsStayWithinTheirBudget() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "recent-heavy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try (0..<7).map { try HeavyTranscript.write(to: folder, session: $0) }
        runMain(timeout: 120) {
            let recent = RecentTranscripts()
            var rows = 0, kept = 0, whole = 0
            // Read as far as the open transcript keeps its rows decoded, then left. The model goes when nothing keeps it.
            @MainActor func visit(_ i: Int) async throws {
                let model = TranscriptModel(sessionID: SessionID("heavy-\(i)"), fileURL: files[i])
                await model.refresh()
                for row in model.rows.suffix(TranscriptModel.cacheLimit) { _ = model.content(for: row) }
                rows = model.decodedRows
                whole += model.rows.suffix(TranscriptModel.closedCacheLimit).reduce(0) { $0 + model.content(for: $1).estimatedBytes }
                recent.keep(model)
                kept += model.decodedRows
            }
            try await visit(6)  // warm-up, pushed out by the six
            (rows, kept, whole) = (0, 0, 0)
            let before = await self.sample()
            for i in 0..<6 { try await visit(i) }
            let after = await self.sample()
            let heap = after.heap - before.heap, footprint = after.footprint - before.footprint
            print(String(format: "MEMORY recent-heavy: heap=+%.1f footprint=+%.1f MB kept=%d rows, 60 each would be ~%.1f MB",
                         heap, footprint, kept, Double(whole) / 1_048_576))
            XCTAssertGreaterThan(rows, 150)
            XCTAssertGreaterThan(kept, 0)
            XCTAssertLessThanOrEqual(heap, 12, "six kept transcripts hold \(heap) MB")
            withExtendedLifetime(recent) {}
        }
    }

    // MARK: 4. Spawn/kill cycles

    /// 20 start/stop cycles of a fake `claude` that forks grandchildren. Afterwards no process carries this
    /// test's Marker (audit), the Ledger is empty, and memory grew ≤ 5 MB (the leak-check bound).
    func testSpawnKillCyclesLeaveNoMarkedProcesses() throws {
        let fake = try FakeClaude()
        defer { fake.cleanUp() }
        let supervisor = ProcessSupervisor(ledger: FileProcessLedger(directory: fake.dir), gracePeriod: .seconds(2),
                                           log: { _ in })
        var counter = 0
        func cycle() async throws {
            counter += 1
            let session = SessionID("\(fake.prefix)-\(counter)")
            let process = try await supervisor.start(fake.request(session))
            // bash, its sleep, the subshell, and the subshell's sleep (a grandchild).
            try await until(.seconds(5)) { fake.marked().filter { $0.session == session }.count == 4 }
            XCTAssertEqual(fake.marked().filter { $0.session == session }.map(\.pgid).reduce(into: Set()) { $0.insert($1) },
                           [process.pgid])
            let status = await supervisor.stop(session)
            XCTAssertNotNil(status)
        }
        runMain {
            for _ in 0..<2 { try await cycle() }  // warm-up
            let before = await self.sample()
            let started = ContinuousClock.now
            for _ in 0..<20 { try await cycle() }
            let elapsed = ContinuousClock.now - started
            let after = await self.sample()
            XCTAssertEqual(fake.marked(), [], "processes still carry the Marker")
            let prefix = fake.prefix
            let leaks = try await supervisor.audit(scope: { $0.rawValue.hasPrefix(prefix) })
            XCTAssertEqual(leaks, [])
            let ledger = try await FileProcessLedger(directory: fake.dir).entries()
            XCTAssertEqual(ledger, [])
            let running = await supervisor.runningSessions
            XCTAssertTrue(running.isEmpty)
            self.assertNoLeak("spawn-kill-20x", before, after, extra: [
                "seconds": Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18])
        }
        measure(metrics: [XCTMemoryMetric()], options: measureOptions(3)) {
            runMain { for _ in 0..<3 { try await cycle() } }
        }
        XCTAssertEqual(fake.marked(), [])
    }
}

/// A fake `claude` on copies of /bin/bash and /bin/sleep (the audit can't read the environment of
/// SIP-protected binaries, see ProcessesTests). It forks a child and a grandchild, then waits.
struct FakeClaude {
    let dir: URL
    let prefix = "memory-test-\(UUID().uuidString)"
    let executable: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "MemoryTests-processes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for tool in ["bash", "sleep"] {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/\(tool)"), to: dir.appending(path: tool))
        }
        executable = dir.appending(path: "claude")
        try "#!\(dir.path)/bash\nsleep 60 &\n( sleep 60 & wait ) &\nwait\n".write(to: executable, atomically: true, encoding: .utf8)
        chmod(executable.path, 0o755)
    }

    func request(_ session: SessionID) -> SpawnRequest {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = dir.path + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        return SpawnRequest(executable: executable, arguments: [], environment: env, workingDirectory: dir,
                            session: session, io: .pipes(stdin: .nullDevice))
    }

    /// Live processes carrying one of this test's Marker values.
    func marked() -> [MarkedProcess] {
        ProcessTable.markedProcesses().filter { $0.session.rawValue.hasPrefix(prefix) }
    }

    /// SIGKILLs anything left (pass or fail) and removes the folder.
    func cleanUp() {
        for p in marked() { kill(p.pid, SIGKILL) }
        try? FileManager.default.removeItem(at: dir)
    }
}
