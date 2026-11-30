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
}
