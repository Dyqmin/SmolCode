import Foundation

/// A prompt's text split at fenced code blocks (lines starting with three backticks). An unclosed fence runs to
/// the end. Nothing else of Markdown applies: the user typed plain text.
public enum PromptFences {
    public enum Part: Equatable, Sendable { case text(String), code(String) }

    public static func split(_ text: String) -> [Part] {
        guard text.contains("```") else { return text.isEmpty ? [] : [.text(text)] }
        var parts: [Part] = []
        var prose: [Substring] = [], code: [Substring] = []
        var inCode = false
        func flushProse() {
            let t = prose.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { parts.append(.text(t)) }
            prose = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode { parts.append(.code(code.joined(separator: "\n"))); code = [] } else { flushProse() }
                inCode.toggle()
            } else if inCode {
                code.append(line)
            } else {
                prose.append(line)
            }
        }
        if inCode { parts.append(.code(code.joined(separator: "\n"))) }
        flushProse()
        return parts
    }
}
