import AppCore
import Foundation
import ReadModel
import Testing
@testable import AppUI

/// The rows of real Sessions whose estimated heights are furthest from their real ones, by what they show: for fitting
/// `TranscriptRowHeights.estimate` again (ADR 0189). Prints sizes and counts, nothing a Session says. Runs only when asked:
///
///     ROW_ESTIMATES="/path/a.jsonl:/path/b.jsonl" swift test --filter RowEstimateReport
@MainActor
struct RowEstimateReport {
    nonisolated static let files = (ProcessInfo.processInfo.environment["ROW_ESTIMATES"] ?? "").split(separator: ":").map(String.init)

    @Test(.enabled(if: !files.isEmpty), arguments: [CGFloat(900), 600, 450])
    func furthestRows(width: CGFloat) async throws {
        struct Row { let kind: String; let estimated, real: CGFloat; let file, row: Int; let parts: String }
        var rows: [Row] = [], corrections: [Double] = []
        for (f, path) in Self.files.enumerated() {
            let model = TranscriptModel(sessionID: SessionID("report"), fileURL: URL(fileURLWithPath: path))
            await model.refresh()
            let heights = TranscriptTable.Coordinator(transcript: model).heights, column = heights.layoutWidth(column: width)
            let from = rows.count
            for (i, r) in model.rows.enumerated() {
                let estimated = heights.estimate(r, at: column), real = autoreleasepool { heights.measure(r, heights.key(r), at: column) }
                rows.append(Row(kind: String(String(describing: r).prefix { $0 != "(" }), estimated: estimated, real: real, file: f, row: i, parts: parts(of: r, model)))
            }
            // How much the rows of a screen scrolled up change the document's height, too tall and too short cancelling out. About
            // what the knob moves near the end; its place depends on where the view is, too.
            var document = rows[from...].reduce(0) { $0 + $1.estimated }, screen: CGFloat = 0, off: CGFloat = 0, worst: CGFloat = 0
            for r in rows[from...].reversed() {
                document += r.real - r.estimated; screen += r.real; off += r.real - r.estimated
                if screen >= 900 { worst = max(worst, abs(off) / document * 100); screen = 0; off = 0 }
            }
            corrections.append(Double(worst))
        }
        print("\(Int(width)) pt: \(rows.count) rows, \(rows.count { abs($0.real - $0.estimated) > 200 }) off by over 200 pt; the furthest a screen's rows change the document's height, by Session: \(corrections.map { String(format: "%.1f %%", $0) }.joined(separator: ", "))")
        for (kind, all) in Dictionary(grouping: rows, by: \.kind).sorted(by: { $0.key < $1.key }) {
            let errors = all.map { abs($0.real - $0.estimated) }.sorted()
            print("  \(kind): \(all.count) rows, off by \(Int(errors[errors.count / 2])) (half), \(Int(errors[errors.count * 9 / 10])) (90 %), \(Int(errors.last!)) at most")
        }
        for r in rows.sorted(by: { abs($0.real - $0.estimated) > abs($1.real - $1.estimated) }).prefix(12) {
            print("  \(Int(r.real - r.estimated)): \(r.kind) \(r.file)/\(r.row), \(Int(r.estimated)) → \(Int(r.real)); \(r.parts)")
        }
    }

    private func parts(of r: TranscriptRow, _ model: TranscriptModel) -> String {
        var parts = ["files \(model.turnChanges(for: r).count)"]
        switch model.content(for: r) {
        case .assistant(let blocks, let thinking, _):
            func count(_ name: String) -> Int { blocks.count { "\($0)".hasPrefix(name) } }
            parts.append("blocks \(blocks.count), code \(count("code")), tables \(count("table")), thinking \(thinking != nil)")
        case .prompt(let text, _, let images): parts.append("lines \(text.split(separator: "\n", omittingEmptySubsequences: false).count), fences \(text.split(separator: "```").count - 1), images \(images.count)")
        case .toolRun(_, let steps, let failed): parts.append("steps \(steps.count), failed \(failed)")
        default: break
        }
        return parts.joined(separator: ", ")
    }
}
