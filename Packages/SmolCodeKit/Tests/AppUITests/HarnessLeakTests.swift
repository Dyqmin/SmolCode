import Foundation
import Testing

/// Shared code in AppUI doesn't know which harness it has: that's for the drivers (ADRs 0222, 0223). Ask `driver(of:)` or `has(_:_:)`; if neither
/// can answer, `HarnessDriver` lacks a question.
struct HarnessLeakTests {
    /// A harness by name, or one of its types. A path (`".codex"`) isn't one.
    private static let harness = try! NSRegularExpression(pattern: #"isCodex|isClaude|(?<!["/\w~])\.(codex|claudeCode)\b|\b(Claude|Codex)Driver\b|\bCodex(Session|Runner|Rollout|Turns|Catalog|Launching)\b"#)
    /// Claude Code's driver or Runner, reached around the protocol.
    private static let claude = try! NSRegularExpression(pattern: #"harnesses\.claude\b|\.claude\?|\bHeadlessRunner\b"#)
    /// Claude Code's own features that aren't a part of its driver yet (ADR 0223, "Not yet"): plan mode, the terminal, Remote Control, MCP, the
    /// context report, Accounts. Lines per file. Only ever lower these.
    private static let left = ["AppModel.swift": 5, "AppModel+MCP.swift": 1, "Accounts.swift": 1, "PlanMode.swift": 4, "NativeReports.swift": 1,
                               "SessionRuntime.swift": 1]

    private static let comment = try! NSRegularExpression(pattern: #"(^|\s)//.*"#)

    private static func matches(_ pattern: NSRegularExpression, _ line: String) -> Bool {
        pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    /// The line without its comment and without names, which may be shown anywhere.
    private static func code(_ line: String) -> String {
        comment.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
            .replacingOccurrences(of: "Harness.claudeCode.agentName", with: "")
    }

    @Test func sharedCodeNamesNoHarness() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/AppUI").standardizedFileURL
        let files = try #require(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && !$0.path.contains("/Harnesses/") && $0.lastPathComponent != "HarnessViews.swift" }
        try #require(files.count > 50)
        var found: [String: Int] = [:]
        for file in files {
            let name = file.lastPathComponent
            for (i, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                let code = Self.code(line)
                if Self.matches(Self.claude, code) || name == "NativeReports.swift" && code.contains("ClaudeDriver.modelChoices") {
                    found[name, default: 0] += 1
                } else if Self.matches(Self.harness, code) {
                    Issue.record("\(name):\(i + 1) names a harness: \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        #expect(found == Self.left, "More: put it in the driver. Fewer: lower the number here.")
    }

    @Test func aCheckIsFound() {
        for line in ["if harness(of: id) == .codex {", "case .claudeCode: 1", "runner as? CodexRunner", "model.isCodex(id)"] {
            #expect(Self.matches(Self.harness, Self.code(line)), "\(line)")
        }
        for line in ["let home = home.appending(path: \".codex\")", "/// Not for .codex", "var agent = Harness.claudeCode.agentName", "paths.codexHome"] {
            #expect(!Self.matches(Self.harness, Self.code(line)), "\(line)")
        }
    }
}
