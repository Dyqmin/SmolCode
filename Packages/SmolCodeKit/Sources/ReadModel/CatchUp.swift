import AppCore
import Foundation

/// "Since you last looked" (glossary: Catch-up card). Built deterministically from the JSONL bytes in
/// `[lastSeenOffset, end)`: the same bytes always give the same card, and no model is called (ADR 0017).
public struct CatchUp: Sendable, Equatable {
    public struct Command: Sendable, Equatable {
        public var command: String
        /// nil while the result hasn't arrived.
        public var passed: Bool?
    }

    /// Files touched by Edit / MultiEdit / Write / NotebookEdit, in first-touched order, without duplicates.
    public var filesChanged: [String] = []
    /// Bash commands with pass/fail, in order.
    public var commands: [Command] = []
    /// The last assistant text in the range: the agent's question or conclusion.
    public var lastMessage: String?
    /// True when the last message ends with a question (the agent is waiting on the user).
    public var endsWithQuestion: Bool { lastMessage?.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") ?? false }
    public var prompts = 0
    public var failedCommands: Int { commands.filter { $0.passed == false }.count }
    /// Where the card's range ended (what "seen" moves to when the card is dismissed).
    public var endOffset: ByteOffset = 0

    public var isEmpty: Bool { filesChanged.isEmpty && commands.isEmpty && lastMessage == nil }

    public init() {}

    static let editTools: Set<String> = ["Edit", "MultiEdit", "Write", "NotebookEdit"]

    /// Folds one entry in. Order matters; feed entries in file order.
    public mutating func add(_ entry: TranscriptEntry, pending: inout [String: Int]) {
        switch entry {
        case .assistant(let m, let blocks):
            guard !m.isSidechain else { return }
            var text: [String] = []
            for block in blocks {
                switch block {
                case .text(let t): text.append(t)
                case .toolUse(let id, let name, let input):
                    if Self.editTools.contains(name),
                       let path = input["file_path"]?.stringValue ?? input["notebook_path"]?.stringValue,
                       !filesChanged.contains(path) {
                        filesChanged.append(path)
                    }
                    if name == "Bash", let cmd = input["command"]?.stringValue {
                        commands.append(Command(command: cmd, passed: nil))
                        pending[id] = commands.count - 1
                    }
                default: break
                }
            }
            let joined = text.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { lastMessage = joined }
        case .toolResults(let m, let results):
            guard !m.isSidechain else { return }
            for r in results {
                if let i = pending.removeValue(forKey: r.toolUseID) { commands[i].passed = !r.isError }
            }
        case .userPrompt(let m, _):
            if m.isRealPrompt { prompts += 1 }
        default:
            break
        }
    }
}

extension TranscriptFileReader {
    /// Builds the Catch-up card for `[from, end)` in one streaming pass.
    public func catchUp(from: ByteOffset, upTo end: ByteOffset? = nil) throws -> CatchUp {
        var card = CatchUp()
        var pending: [String: Int] = [:]
        card.endOffset = try forEachEntry(from: from, upTo: end) { card.add($0, pending: &pending) }
        return card
    }
}
