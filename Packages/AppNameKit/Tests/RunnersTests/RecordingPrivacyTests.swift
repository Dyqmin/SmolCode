import Foundation
import Testing

/// What the CLI simulator commits (scripts/sim/schema: the schema and content-free skeletons derived from local
/// recordings, ADR 0076, 0077) must never contain this machine's home folder, user name, the words of the
/// account's full name, a path outside /Users/test, or a real-looking ID. (The same check runs in
/// scripts/sim/derive-schema before writing.)
@Suite struct RecordingPrivacyTests {
    static let folder: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("scripts/sim/schema/claude-code")

    static var profile: [String: Any] {
        let url = folder.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("profiles/claude-code.json")
        return (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
    }

    static var markers: [String] {
        let home = NSHomeDirectory()
        let user = NSUserName()
        var marks: Set<String> = [home, "/Users/\(user)", user]
        for word in NSFullUserName().split(whereSeparator: { $0 == " " || $0 == "," }) where word.count >= 4 {
            marks.insert(String(word))
        }
        return marks.filter { !$0.isEmpty && $0 != "test" }.sorted()
    }

    static func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".jsonl") || $0.hasSuffix(".json") }
    }

    /// The file's text plus each streamed key's fragments joined in order: a path split across deltas (a tool
    /// input's partial JSON) is only visible joined.
    static func text(of file: String) throws -> String {
        let raw = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
        let stream = (profile["skeleton"] as? [String: Any])?["stream"] as? [String: Any]
        let keys = stream?["joined_keys"] as? [String] ?? []
        var parts: [String: String] = [:]
        func walk(_ o: Any) {
            if let d = o as? [String: Any] {
                for (k, v) in d {
                    if keys.contains(k), let s = v as? String { parts[k, default: ""] += s } else { walk(v) }
                }
            } else if let a = o as? [Any] {
                a.forEach(walk)
            }
        }
        for line in raw.split(separator: "\n") {
            guard let outer = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let inner = outer["line"] as? String,
                  let obj = try? JSONSerialization.jsonObject(with: Data(inner.utf8)) else { continue }
            walk(obj)
        }
        return raw + "\n" + keys.compactMap { parts[$0] }.joined(separator: "\n")
    }

    @Test func skeletonsExist() throws {
        #expect(try Self.files().contains { $0.hasSuffix(".jsonl") })
    }

    @Test func committedFilesHoldNothingPrivate() throws {
        let patterns = try Self.markers.map { mark in
            (mark, try NSRegularExpression(pattern: "(?<![A-Za-z0-9])" + NSRegularExpression.escapedPattern(for: mark) + "(?![A-Za-z0-9])",
                                           options: .caseInsensitive))
        }
        let rules = Self.profile["anonymize"] as? [String: Any] ?? [:]
        let forbidden = try (rules["forbidden"] as? [String] ?? []).map { try NSRegularExpression(pattern: $0) }
        for file in try Self.files() {
            let text = try Self.text(of: file)
            let range = NSRange(text.startIndex..., in: text)
            for (mark, regex) in patterns {
                #expect(regex.firstMatch(in: text, range: range) == nil, "\(file) contains \(mark)")
            }
            for regex in forbidden {
                #expect(regex.firstMatch(in: text, range: range) == nil, "\(file) matches \(regex.pattern)")
            }
        }
    }

    /// API request/message/tool IDs and thinking signatures can be traced to the account that recorded them, so
    /// the recorder replaces them (and every UUID) with synthetic values: the profile's `anonymize` section.
    @Test func committedFilesHoldNoRealIDs() throws {
        let rules = try #require(Self.profile["anonymize"] as? [String: Any])
        let patterns = try #require(rules["patterns"] as? [[String: String]])
        let opaqueKeys = rules["opaque_keys"] as? [String] ?? []
        let opaqueValue = rules["opaque_value"] as? String ?? ""
        for file in try Self.files() {
            let text = try Self.text(of: file)
            let range = NSRange(text.startIndex..., in: text)
            for p in patterns {
                let token = try NSRegularExpression(pattern: try #require(p["regex"]))
                let keep = try NSRegularExpression(pattern: try #require(p["keep"]))
                let real = token.matches(in: text, range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
                    .filter { keep.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) == nil }
                #expect(real.isEmpty, "\(file) has \(real.count) real-looking ID(s), e.g. \(real.first?.prefix(12) ?? "")")
            }
            for key in opaqueKeys {
                let rx = try NSRegularExpression(pattern: #"\\?""# + NSRegularExpression.escapedPattern(for: key) + #"\\?":\\?"([^"\\]+)"#)
                let values = rx.matches(in: text, range: range).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
                #expect(values.allSatisfy { $0 == opaqueValue }, "\(file) has a \(key) that isn't \(opaqueValue)")
            }
        }
    }
}
