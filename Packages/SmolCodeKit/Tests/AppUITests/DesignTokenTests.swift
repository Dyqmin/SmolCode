import Foundation
import Testing

/// AppUI uses the design tokens (`Theme`: spacing, radius, type, controls) instead of raw numbers for padding,
/// stack spacing, corner radii, font sizes and control sizes (ADR 0075, visual-design.md). 0 and 1 are fine
/// (no space, hairlines). A line that really needs a raw value says why after `// raw:`.
struct DesignTokenTests {
    /// A number of 2 or more that isn't part of a decimal or an identifier.
    private static let number = #"(?<![\w.])([2-9]|[1-9]\d+)(?![\w.])"#

    private static let rules: [(name: String, pattern: String)] = [
        ("padding", #"\.padding\([^)]*"# + number),
        ("stack spacing", #"\bspacing: [^,)]*"# + number),
        ("corner radius", #"\b(?:cornerRadius|radius): [^,)]*"# + number),
        ("font size", #"\.(?:system|ui|uiMono|reply|replyMono)\(size: [^,)]*"# + number),
        ("control size", #"\.frame\((?:width|height): (?:22|26)\b"#),
    ]

    /// In the feature folders too.
    private static func swiftFiles(in dir: URL) throws -> [URL] {
        let all = try #require(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
        let files = all.filter { $0.pathExtension == "swift" }
        try #require(files.count > 50)
        return files
    }

    @Test func appUIUsesTokensNotRawNumbers() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/AppUI").standardizedFileURL
        let files = try Self.swiftFiles(in: dir)
        let regexes = try Self.rules.map { ($0.name, try NSRegularExpression(pattern: $0.pattern)) }
        var found: [String] = []
        for file in files.sorted(by: { $0.path < $1.path }) {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (i, full) in lines.enumerated() {
                if full.contains("// raw:") { continue }
                // Code only: drop a trailing comment, and string literals (help texts mention numbers).
                var line = full.components(separatedBy: "//").first ?? ""
                line = line.replacingOccurrences(of: #""(?:[^"\\]|\\.)*""#, with: "\"\"", options: .regularExpression)
                if line.contains(".shadow(") { continue }  // a shadow's blur radius isn't a corner
                let range = NSRange(line.startIndex..., in: line)
                for (name, regex) in regexes where regex.firstMatch(in: line, range: range) != nil {
                    found.append("\(file.lastPathComponent):\(i + 1): raw \(name): \(full.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        #expect(found.isEmpty, "Use Theme tokens (or say why after `// raw:`):\n\(found.joined(separator: "\n"))")
    }

    /// Text levels are `.textSecondary` and so on, never SwiftUI's `.secondary`: on a `Text` that one ignores the theme's
    /// colors and fades the first level (ADR 0184).
    @Test func textLevelsAreTheThemes() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/AppUI").standardizedFileURL
        let level = #"\.(?:secondary|tertiary|quaternary)\b"#
        let regex = try NSRegularExpression(pattern: #"(?:foregroundStyle|AnyShapeStyle)\("# + level + #"|foregroundStyle\([^()]*[?:] "# + level)
        for file in try Self.swiftFiles(in: dir) {
            for (i, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                let code = line.components(separatedBy: "//").first ?? ""
                #expect(regex.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) == nil,
                        "\(file.lastPathComponent):\(i + 1): use .textSecondary, .textTertiary or .textQuaternary")
            }
        }
    }
}
