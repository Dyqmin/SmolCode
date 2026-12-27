import AppCore
import Diagnostics
import Foundation
import Highlighting
import Processes
import ReadModel
import XCTest
@testable import AppUI

/// The result of one scenario run in a child process: settled `phys_footprint` after each phase.
struct ScenarioResult: Codable {
    struct Phase: Codable {
        var name: String
        var mb: Double
    }

    /// In order; the first is the child's baseline (nothing of ours touched yet).
    var phases: [Phase] = []
    /// The kernel's footprint peak over the child's lifetime (MB).
    var peakMB = 0.0
    var notes: [String: Double] = [:]

    func mb(_ name: String) -> Double { phases.first { $0.name == name }?.mb ?? .nan }
    var baselineMB: Double { phases.first?.mb ?? .nan }

    func line() -> String {
        (phases.map { String(format: "%@=%.1f", $0.name, $0.mb) } + [String(format: "peak=%.1f", peakMB)]
            + notes.sorted { $0.key < $1.key }.map { String(format: "%@=%.2f", $0.key, $0.value) })
            .joined(separator: " ")
    }
}

private enum ScenarioEnvironment {
    static let scenario = "MEMORY_SCENARIO"
    static let fixtures = "MEMORY_FIXTURES"
    static let support = "MEMORY_SUPPORT"
    static let output = "MEMORY_OUTPUT"
}

/// Runs `MemoryScenarioHost` for one scenario in a fresh `xctest` process (the same tool and bundle as this
/// run) and returns what it measured.
func runScenarioInChild(_ name: String, data: MemoryFixtures.Data, support: URL,
                        environment extra: [String: String] = [:]) throws -> ScenarioResult {
    let output = data.root.appending(path: "result-\(name)-\(UUID().uuidString).json")
    let log = data.root.appending(path: "result-\(name).log")
    FileManager.default.createFile(atPath: log.path, contents: nil)
    var env = ProcessInfo.processInfo.environment
    env[ScenarioEnvironment.scenario] = name
    env[ScenarioEnvironment.fixtures] = String(decoding: try JSONEncoder().encode(data), as: UTF8.self)
    env[ScenarioEnvironment.support] = support.path
    env[ScenarioEnvironment.output] = output.path
    env.merge(extra) { $1 }
    let p = Process()
    p.executableURL = try XCTUnwrap(Bundle.main.executableURL)
    p.arguments = ["-XCTest", "MemoryTests.MemoryScenarioHost/testScenario", Bundle(for: MemoryScenarioHost.self).bundlePath]
    p.environment = env
    let handle = try FileHandle(forWritingTo: log)
    p.standardOutput = handle
    p.standardError = handle
    try p.run()
    p.waitUntilExit()
    try handle.close()
    guard p.terminationStatus == 0, let json = try? Data(contentsOf: output) else {
        let tail = (try? String(contentsOf: log, encoding: .utf8)).map { String($0.suffix(3000)) } ?? ""
        throw NSError(domain: "MemoryScenario", code: Int(p.terminationStatus),
                      userInfo: [NSLocalizedDescriptionKey: "scenario \(name) failed (\(p.terminationStatus)):\n\(tail)"])
    }
    return try JSONDecoder().decode(ScenarioResult.self, from: json)
}

/// The child side: does nothing (skips) unless `MEMORY_SCENARIO` names a scenario.
@MainActor
final class MemoryScenarioHost: XCTestCase {
    private var result = ScenarioResult()

    private func phase(_ name: String) async {
        result.phases.append(.init(name: name, mb: await settledMB()))
    }

    func testScenario() throws {
        let env = ProcessInfo.processInfo.environment
        guard let name = env[ScenarioEnvironment.scenario] else {
            throw XCTSkip("Runs only as a child process of MemoryTests.")
        }
        let data = try JSONDecoder().decode(MemoryFixtures.Data.self,
                                            from: Data(try XCTUnwrap(env[ScenarioEnvironment.fixtures]).utf8))
        let support = URL(fileURLWithPath: try XCTUnwrap(env[ScenarioEnvironment.support]))
        let defaults = ["workspaceRecency", "selectedWorkspaceId"].map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer { for (key, value) in defaults { UserDefaults.standard.set(value, forKey: key) } }

        runMain(timeout: 120) {
            await self.phase("baseline")
            let install = try AppInstall(data, support: support)
            switch name {
            case "warm-launch":
                let model = try await install.launch()
                await self.phase("launched")
                // `start()` also audits every process for the Marker (reads each one's arguments).
                _ = ProcessTable.markedProcesses()
                await self.phase("audited")
                withExtendedLifetime(model) {}
            case "cold-launch":
                let model = try AppModel(paths: install.paths)
                await model.indexInBackground()
                await self.phase("indexed")
                for (ws, repos) in MemoryFixtures.workspaces { try model.workspaces.create(name: ws, repos: repos) }
                try model.store.importEveryFolderSession()
                try await until { !model.workspaces.sidebar.sections.isEmpty }
                await self.phase("launched")
            case "huge-transcript":
                let model = try await install.launch()
                await self.phase("launched")
                let started = ContinuousClock.now
                try await model.open(data.largeID, size: data.largeSize)
                let elapsed = ContinuousClock.now - started
                await self.phase("opened")
                self.result.notes["rows"] = Double(model.transcript?.rows.count ?? 0)
                self.result.notes["openSeconds"] = Double(elapsed.components.attoseconds) / 1e18 + Double(elapsed.components.seconds)
                self.result.notes["fileMB"] = Double(data.largeSize) / 1_048_576
            case "changes":
                // The diff view over 2,000 edits, every snippet highlighted (M2 step 33).
                let model = try await install.launch()
                await self.phase("launched")
                let url = try EditHeavyTranscript.write(count: 2000)
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                let changes = try FileChanges.read(TranscriptFileReader(fileURL: url))
                await self.phase("read")
                self.result.notes["heapAfterRead"] = MemoryFootprint.megabytes(MemoryFootprint.mallocInUse())
                self.result.notes["fileMB"] = Double((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0) / 1_048_576
                var lines = 0
                for change in changes {
                    for edit in change.edits {
                        lines += SyntaxHighlighting.lines(edit.oldText, language: CodeLanguage("typescript")).count
                        lines += SyntaxHighlighting.lines(edit.newText, language: CodeLanguage("typescript")).count
                    }
                }
                await self.phase("highlighted")
                self.result.notes["files"] = Double(changes.count)
                self.result.notes["highlightedLines"] = Double(lines)
                withExtendedLifetime((model, changes)) {}
            default:
                XCTFail("unknown scenario \(name)")
            }
            self.result.peakMB = MemoryFootprint.megabytes(MemoryFootprint.peak() ?? 0)
        }
        let output = URL(fileURLWithPath: try XCTUnwrap(env[ScenarioEnvironment.output]))
        try JSONEncoder().encode(result).write(to: output)
    }
}
