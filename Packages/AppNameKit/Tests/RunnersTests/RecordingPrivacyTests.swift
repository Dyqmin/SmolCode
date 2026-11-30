import Foundation
import Testing

/// Committed simulator recordings (scripts/sim/recordings, ADR 0076) hold real CLI output, scrubbed to
/// /Users/test/…. They must never contain this machine's home folder, user name or the words of the account's
/// full name. (The same check runs in scripts/record-claude before a recording is written.)
@Suite struct RecordingPrivacyTests {
    static let recordings: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("scripts/sim/recordings")

    static var markers: [String] {
        let home = NSHomeDirectory()
        let user = NSUserName()
        var marks: Set<String> = [home, "/Users/\(user)", user]
        for word in NSFullUserName().split(whereSeparator: { $0 == " " || $0 == "," }) where word.count >= 4 {
            marks.insert(String(word))
        }
        return marks.filter { !$0.isEmpty && $0 != "test" }.sorted()
    }

    @Test func recordingsExist() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.recordings.path).filter { $0.hasSuffix(".jsonl") }
        #expect(!files.isEmpty)
    }

    @Test func recordingsHoldNothingPrivate() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.recordings.path).filter { $0.hasSuffix(".jsonl") }
        let patterns = try Self.markers.map { mark in
            (mark, try NSRegularExpression(pattern: "(?<![A-Za-z0-9])" + NSRegularExpression.escapedPattern(for: mark) + "(?![A-Za-z0-9])",
                                           options: .caseInsensitive))
        }
        for file in files {
            let text = try String(contentsOf: Self.recordings.appendingPathComponent(file), encoding: .utf8)
            for (mark, regex) in patterns {
                let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
                #expect(!found, "\(file) contains \(mark)")
            }
        }
    }

    /// API request/message/tool IDs and thinking signatures can be traced to the account that recorded them, so
    /// the recorder replaces them (and every UUID) with synthetic values: the profile's `anonymize` section.
    @Test func recordingsHoldNoRealIDs() throws {
        let profileURL = Self.recordings.deletingLastPathComponent().appendingPathComponent("profiles/claude-code.json")
        let profile = try JSONSerialization.jsonObject(with: Data(contentsOf: profileURL)) as? [String: Any]
        let rules = try #require(profile?["anonymize"] as? [String: Any])
        let patterns = try #require(rules["patterns"] as? [[String: String]])
        let opaqueKeys = rules["opaque_keys"] as? [String] ?? []
        let opaqueValue = rules["opaque_value"] as? String ?? ""
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.recordings.path).filter { $0.hasSuffix(".jsonl") }
        for file in files {
            let text = try String(contentsOf: Self.recordings.appendingPathComponent(file), encoding: .utf8)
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
