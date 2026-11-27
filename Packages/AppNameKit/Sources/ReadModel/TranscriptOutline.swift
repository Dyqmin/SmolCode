import Foundation

/// One tool call inside a tool run.
public struct ToolStep: Sendable, Equatable {
    public var name: String
    public var toolUseID: String?
    /// Offset of the assistant line holding the `tool_use` block.
    public var callOffset: ByteOffset
    /// Offset of the user line holding the matching `tool_result`, once it arrived.
    public var resultOffset: ByteOffset?
    public var isError: Bool
}

/// One row of the transcript, built from metadata only. The content is decoded when the row is displayed
/// (`TranscriptFileReader.entry(at:)` for each offset), so memory follows what's on screen.
public enum TranscriptRow: Sendable, Equatable, Identifiable {
    case prompt(uuid: String?, offset: ByteOffset)
    /// The text and thinking blocks of one API message (several lines share `message.id`).
    case assistantMessage(messageID: String, offsets: [ByteOffset])
    /// Consecutive tool calls, collapsed into one step. A failing step is always its own run with
    /// `hasError`, so errors never collapse.
    case toolRun(steps: [ToolStep], hasError: Bool)
    case compaction(offset: ByteOffset, trigger: String?, preTokens: Int?)
    /// The summary after a compaction (collapsed by default).
    case compactSummary(offset: ByteOffset)
    case unsupported(offset: ByteOffset, type: String?)

    /// Stable identity: the offset of the row's first line.
    public var id: ByteOffset { firstOffset }

    public var firstOffset: ByteOffset {
        switch self {
        case .prompt(_, let o), .compaction(let o, _, _), .compactSummary(let o), .unsupported(let o, _): o
        case .assistantMessage(_, let offsets): offsets[0]
        case .toolRun(let steps, _): steps[0].callOffset
        }
    }

    /// Every line offset the row needs decoded to render.
    public var offsets: [ByteOffset] {
        switch self {
        case .prompt(_, let o), .compaction(let o, _, _), .compactSummary(let o), .unsupported(let o, _): [o]
        case .assistantMessage(_, let offsets): offsets
        case .toolRun(let steps, _): steps.flatMap { [$0.callOffset] + ($0.resultOffset.map { [$0] } ?? []) }
        }
    }
}

/// Groups metadata into rows, incrementally: call `append` with new entries as the file grows.
///
/// - Grouping by `message.id`; identity by `uuid` (read-model.md).
/// - Agent prose and questions end a tool run; tool runs collapse; errors never collapse.
/// - Sidechain lines, meta prompts and entries with no row (events, titles, hooks) are skipped.
public struct TranscriptOutlineBuilder: Sendable {
    public private(set) var rows: [TranscriptRow] = []
    /// How far the builder has consumed the file.
    public var readOffset: ByteOffset = 0
    public var includeUnsupported: Bool

    /// Index in `rows` of the open tool run, if the last row is one.
    private var openRun: Int?
    /// tool_use ID → (row index, step index), to attach results.
    private var pendingResults: [String: (Int, Int)] = [:]

    public init(includeUnsupported: Bool = false) {
        self.includeUnsupported = includeUnsupported
    }

    public mutating func append(_ m: EntryMetadata) {
        if m.isSidechain { return }
        switch m.type {
        case "user":
            if m.isToolResult {
                for head in m.blocks where head.type == "tool_result" { attachResult(head, offset: m.offset) }
            } else if m.isCompactSummary {
                closeRun()
                rows.append(.compactSummary(offset: m.offset))
            } else if m.isRealPrompt {
                closeRun()
                rows.append(.prompt(uuid: m.uuid, offset: m.offset))
            }
        case "assistant":
            appendAssistant(m)
        case "system" where m.subtype == "compact_boundary":
            closeRun()
            rows.append(.compaction(offset: m.offset, trigger: nil, preTokens: nil))
        default:
            break
        }
    }

    public mutating func appendUnsupported(_ u: UnsupportedLine) {
        guard includeUnsupported else { return }
        closeRun()
        rows.append(.unsupported(offset: u.offset, type: u.type))
    }

    private mutating func appendAssistant(_ m: EntryMetadata) {
        let prose = m.blocks.contains { $0.type == "text" || $0.type == "thinking" }
        let tools = m.blocks.filter { $0.type == "tool_use" }
        if prose {
            let id = m.messageID ?? "line-\(m.offset)"
            if case .assistantMessage(let last, var offsets)? = rows.last, last == id, openRun == nil {
                offsets.append(m.offset)
                rows[rows.count - 1] = .assistantMessage(messageID: id, offsets: offsets)
            } else {
                closeRun()
                rows.append(.assistantMessage(messageID: id, offsets: [m.offset]))
            }
        }
        for head in tools {
            let step = ToolStep(name: head.toolName ?? "tool", toolUseID: head.toolUseID, callOffset: m.offset,
                                resultOffset: nil, isError: false)
            if let run = openRun, case .toolRun(var steps, let err) = rows[run] {
                steps.append(step)
                rows[run] = .toolRun(steps: steps, hasError: err)
                if let id = head.toolUseID { pendingResults[id] = (run, steps.count - 1) }
            } else {
                rows.append(.toolRun(steps: [step], hasError: false))
                openRun = rows.count - 1
                if let id = head.toolUseID { pendingResults[id] = (rows.count - 1, 0) }
            }
        }
        if !prose && tools.isEmpty, m.blocks.contains(where: { !["text", "thinking", "tool_use"].contains($0.type) }) {
            // Only unknown blocks: show the line as an assistant message so nothing silently disappears.
            closeRun()
            rows.append(.assistantMessage(messageID: m.messageID ?? "line-\(m.offset)", offsets: [m.offset]))
        }
    }

    private mutating func attachResult(_ head: BlockHead, offset: ByteOffset) {
        guard let id = head.toolUseID, let (rowIndex, stepIndex) = pendingResults.removeValue(forKey: id),
              case .toolRun(var steps, let hadError) = rows[rowIndex] else { return }
        steps[stepIndex].resultOffset = offset
        steps[stepIndex].isError = head.isError
        guard head.isError else {
            rows[rowIndex] = .toolRun(steps: steps, hasError: hadError)
            return
        }
        // Errors never collapse: split the failing step out into its own run.
        let failing = steps[stepIndex]
        let before = Array(steps[..<stepIndex])
        let after = Array(steps[(stepIndex + 1)...])
        var replacement: [TranscriptRow] = []
        if !before.isEmpty { replacement.append(.toolRun(steps: before, hasError: false)) }
        replacement.append(.toolRun(steps: [failing], hasError: true))
        if !after.isEmpty { replacement.append(.toolRun(steps: after, hasError: false)) }
        rows.replaceSubrange(rowIndex...rowIndex, with: replacement)
        // Re-point pending results and the open run at the shifted rows.
        let shift = replacement.count - 1
        for (key, (r, s)) in pendingResults {
            if r > rowIndex { pendingResults[key] = (r + shift, s) }
            else if r == rowIndex { pendingResults[key] = s < stepIndex ? (rowIndex, s) : (rowIndex + replacement.count - 1, s - stepIndex - 1) }
        }
        if let run = openRun {
            if run > rowIndex { openRun = run + shift }
            else if run == rowIndex { openRun = after.isEmpty ? nil : rowIndex + replacement.count - 1 }
        }
    }

    private mutating func closeRun() { openRun = nil }
}

/// Summary of a tool run for its collapsed row: "Read 6 files · edited 2 · ran 3 commands ✓".
public enum ToolRunSummary {
    public static func text(for steps: [ToolStep]) -> String {
        var counts: [(String, Int)] = []
        func add(_ key: String) {
            if let i = counts.firstIndex(where: { $0.0 == key }) { counts[i].1 += 1 } else { counts.append((key, 1)) }
        }
        for s in steps {
            switch s.name {
            case "Read": add("read")
            case "Edit", "MultiEdit", "Write", "NotebookEdit": add("edited")
            case "Bash": add("ran")
            case "Grep", "Glob": add("searched")
            case "WebFetch", "WebSearch": add("web")
            case "Task", "Agent": add("agent")
            default: add(s.name)
            }
        }
        let parts = counts.enumerated().map { index, pair -> String in
            let (key, n) = pair
            let phrase: String = switch key {
            case "read": "read \(n) file\(n == 1 ? "" : "s")"
            case "edited": "edited \(n) file\(n == 1 ? "" : "s")"
            case "ran": "ran \(n) command\(n == 1 ? "" : "s")"
            case "searched": "searched \(n)×"
            case "web": "\(n) web lookup\(n == 1 ? "" : "s")"
            case "agent": "\(n) subagent\(n == 1 ? "" : "s")"
            default: n == 1 ? "used \(key)" : "used \(key) \(n)×"
            }
            return index == 0 ? phrase.prefix(1).uppercased() + phrase.dropFirst() : phrase
        }
        let done = steps.allSatisfy { $0.resultOffset != nil }
        let failed = steps.contains { $0.isError }
        return parts.joined(separator: " · ") + (failed ? " ✗" : done ? " ✓" : " …")
    }
}

extension TranscriptFileReader {
    /// Builds (or extends) an outline from `builder.readOffset` to the end of the file, streaming.
    public func extendOutline(_ builder: inout TranscriptOutlineBuilder) throws {
        var b = builder
        b.readOffset = try forEachMetadata(from: b.readOffset, { b.append($0) }, unsupported: { b.appendUnsupported($0) })
        builder = b
    }
}
