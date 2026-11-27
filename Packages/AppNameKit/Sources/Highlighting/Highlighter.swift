import Foundation
import Synchronization
import SwiftTreeSitter
import TreeSitterBash
import TreeSitterJavaScript
import TreeSitterJSON
import TreeSitterPython
import TreeSitterSwift
import TreeSitterTSX
import TreeSitterTypeScript

/// A language the app can highlight (requirements: tree-sitter, no JavaScriptCore highlighters). Anything
/// else stays plain text.
public enum CodeLanguage: String, Sendable, CaseIterable {
    case swift, python, javascript, typescript, tsx, json, bash

    /// From a Markdown fence tag (`ts`, `py`, `sh`, …).
    public init?(fenceTag: String?) {
        guard let tag = fenceTag?.lowercased().trimmingCharacters(in: .whitespaces), !tag.isEmpty else { return nil }
        switch tag {
        case "swift": self = .swift
        case "py", "python", "python3": self = .python
        case "js", "javascript", "jsx", "mjs", "cjs", "node": self = .javascript
        case "ts", "typescript", "mts", "cts": self = .typescript
        case "tsx": self = .tsx
        case "json", "jsonc", "json5": self = .json
        case "sh", "bash", "zsh", "shell", "console", "shellscript": self = .bash
        default: return nil
        }
    }

    /// From a file path's extension (the diff view).
    public init?(path: String) {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "tsx": self = .tsx
        case "jsx": self = .javascript
        case "sh", "bash", "zsh": self = .bash
        default: self.init(fenceTag: ext)
        }
    }

    fileprivate var tsLanguage: OpaquePointer {
        switch self {
        case .swift: tree_sitter_swift()
        case .python: tree_sitter_python()
        case .javascript: tree_sitter_javascript()
        case .typescript: tree_sitter_typescript()
        case .tsx: tree_sitter_tsx()
        case .json: tree_sitter_json()
        case .bash: tree_sitter_bash()
        }
    }

    /// Query files, in order. TypeScript's queries only add to JavaScript's (as in the grammar repos).
    fileprivate var queryFiles: [String] {
        switch self {
        case .typescript, .tsx: ["javascript", "typescript"]
        default: [rawValue]
        }
    }
}

/// One highlighted range: a UTF-16 range of the source and its capture name (`keyword`, `string.special`, …).
public struct HighlightSpan: Sendable, Equatable {
    public var range: NSRange
    public var name: String
}

/// Parses text with tree-sitter and runs the language's highlight query. Pure and synchronous: callers pick
/// the thread. Languages load lazily, once.
public final class Highlighter: Sendable {
    public static let shared = Highlighter()
    /// Longer text stays plain: highlighting is for reading snippets, not whole generated files.
    public static let maxLength = 200_000

    private let configurations = Mutex<[CodeLanguage: LanguageConfiguration?]>([:])

    public init() {}

    public func spans(for text: String, language: CodeLanguage) -> [HighlightSpan] {
        guard !text.isEmpty, text.utf16.count <= Self.maxLength, let config = configuration(language),
              let query = config.queries[.highlights] else { return [] }
        let parser = Parser()
        guard (try? parser.setLanguage(config.language)) != nil, let tree = parser.parse(text) else { return [] }
        let matches = query.execute(in: tree).resolve(with: .init(string: text))
        // Sorted less specific first; later spans win where they overlap (the renderer applies them in order).
        return matches.highlights().map { HighlightSpan(range: $0.range, name: $0.name) }
    }

    private func configuration(_ language: CodeLanguage) -> LanguageConfiguration? {
        if let cached = configurations.withLock({ $0[language] }) { return cached }
        let config = Self.load(language)
        configurations.withLock { $0[language] = config }
        return config
    }

    private static func load(_ language: CodeLanguage) -> LanguageConfiguration? {
        let tsLanguage = Language(language.tsLanguage)
        let source = language.queryFiles.compactMap { name -> String? in
            Bundle.module.url(forResource: name, withExtension: "scm", subdirectory: "queries")
                .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        }.joined(separator: "\n")
        guard let query = try? Query(language: tsLanguage, data: Data(source.utf8)) else { return nil }
        return LanguageConfiguration(tsLanguage, name: language.rawValue, queries: [.highlights: query])
    }
}
