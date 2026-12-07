import Foundation
import GialloFFI

/// A language the highlighter has a grammar for (giallo's TextMate grammars, ADR 0111): its grammar name or an
/// alias, such as `swift`, `ts` or `angular-html`. Anything else stays plain text.
public struct CodeLanguage: Sendable, Hashable, CustomStringConvertible {
    /// The name or alias as giallo knows it, lowercased.
    public let id: String

    /// Only languages with a grammar; nil otherwise.
    public init?(_ id: String) {
        let id = id.lowercased()
        guard !id.isEmpty, giallo_has_language(id) else { return nil }
        self.id = id
    }

    /// From a Markdown fence tag (`ts`, `py`, `sh`, …).
    public init?(fenceTag: String?) {
        guard let tag = fenceTag?.trimmingCharacters(in: .whitespaces), !tag.isEmpty else { return nil }
        self.init(Self.fenceAliases[tag.lowercased()] ?? tag)
    }

    /// From a file path (the diff view): names a grammar can't be told by extension first, then the extension.
    public init?(path: String) {
        let name = (path as NSString).lastPathComponent.lowercased()
        if let language = Self.fileNames.first(where: { name.hasSuffix($0.suffix) })?.language {
            self.init(language)
            return
        }
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty else { return nil }
        self.init(Self.extensions[ext] ?? ext)
    }

    public var description: String { id }

    /// Markdown, whose code is in fenced blocks of other languages.
    public var isMarkdown: Bool { id == "md" || id == "markdown" }

    /// The language of the fenced code block that line `line` (1-based) of Markdown `text` sits in: nil outside a
    /// block, on a fence line, or for a tag without a grammar. A line highlighted alone (a Find in Files row) has no
    /// fence around it, so Markdown would leave its code plain.
    public static func fenced(line: Int, in text: String) -> CodeLanguage? {
        var open: (marker: Character, length: Int, language: CodeLanguage?)?
        var number = 0
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            number += 1
            if number > line { break }
            let trimmed = raw.drop { $0 == " " || $0 == "\t" }
            guard let marker = trimmed.first, marker == "`" || marker == "~" else { continue }
            let length = trimmed.prefix { $0 == marker }.count
            guard length >= 3 else { continue }
            let rest = trimmed.dropFirst(length).trimmingCharacters(in: .whitespacesAndNewlines)
            if let o = open {
                if marker == o.marker, length >= o.length, rest.isEmpty { open = nil; if number == line { return nil } }
            } else if !(marker == "`" && rest.contains("`")) {
                open = (marker, length, CodeLanguage(fenceTag: rest.split(separator: " ").first.map(String.init)))
                if number == line { return nil }
            }
        }
        return open?.language
    }

    /// Fence tags that aren't a grammar alias.
    private static let fenceAliases = ["console": "shellscript", "shell-session": "shellscript", "node": "javascript"]

    /// File names that pick a different grammar than their extension (Angular templates are `.html`).
    private static let fileNames: [(suffix: String, language: String)] = [
        (".component.html", "angular-html"), (".component.ts", "angular-ts"),
        ("dockerfile", "docker"), ("makefile", "make"), ("cmakelists.txt", "cmake"),
    ]

    /// Extensions that aren't a grammar name or alias.
    private static let extensions = [
        "h": "c", "hpp": "cpp", "hh": "cpp", "cc": "cpp", "cxx": "cpp", "m": "objective-c", "mm": "objective-cpp",
        "mjs": "javascript", "cjs": "javascript", "htm": "html",
        "gradle": "groovy", "plist": "xml", "entitlements": "xml",
    ]
}

/// One highlighted range: a UTF-16 range of the source and its role (`keyword`, `string.special`, …), named like
/// the names `SyntaxPalette` matches (the tree-sitter capture names it was written for). Spans don't overlap.
public struct HighlightSpan: Sendable, Equatable {
    public var range: NSRange
    public var name: String

    public init(range: NSRange, name: String) {
        self.range = range
        self.name = name
    }
}

/// Highlights text with giallo (Rust, through `GialloFFI`). Pure and synchronous: callers pick the thread. The
/// grammars load once, on first use or `warmUp()` (about 25 ms).
public final class Highlighter: Sendable {
    public static let shared = Highlighter()
    /// Longer text stays plain: about 30,000 lines, which highlight in ~0.2 s off the main thread (the Files
    /// panel shows files up to 1 MB, ADR 0112).
    public static let maxLength = 1_000_000

    public init() {}

    /// Loads the grammars ahead of the first highlight.
    public func warmUp() { giallo_warm_up() }

    public func spans(for text: String, language: CodeLanguage) -> [HighlightSpan] {
        guard !text.isEmpty, text.utf16.count <= Self.maxLength else { return [] }
        var text = text
        var result = GialloSpans(spans: nil, count: 0)
        let status = text.withUTF8 { utf8 in giallo_highlight(utf8.baseAddress, utf8.count, language.id, &result) }
        guard status == GialloStatusOK else { return [] }
        defer { giallo_spans_free(result) }
        return UnsafeBufferPointer(start: result.spans, count: result.count).map { span in
            HighlightSpan(range: NSRange(location: Int(span.location), length: Int(span.length)),
                          name: Self.roleNames[Int(span.role)])
        }
    }

    /// The same spans as `spans(for:language:)`, packed 4 bytes each (`PackedSpans`), for text kept a while.
    public func packedSpans(for text: String, language: CodeLanguage) -> PackedSpans {
        guard !text.isEmpty, text.utf16.count <= Self.maxLength else { return PackedSpans() }
        var text = text
        var result = GialloSpans(spans: nil, count: 0)
        let status = text.withUTF8 { utf8 in giallo_highlight(utf8.baseAddress, utf8.count, language.id, &result) }
        guard status == GialloStatusOK else { return PackedSpans() }
        defer { giallo_spans_free(result) }
        var packed = PackedSpans()
        packed.reserve(result.count)
        for span in UnsafeBufferPointer(start: result.spans, count: result.count) {
            packed.append(location: span.location, length: span.length, role: span.role)
        }
        return packed
    }

    /// Role names by index, from the library (index 0 is "no role" and never appears in a span).
    static let roleNames: [String] = (0...255).map { role in
        giallo_role_name(UInt8(role)).map { String(cString: $0) } ?? ""
    }
}
