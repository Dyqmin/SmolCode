import Layouts
import ReadModel
import SwiftUI

/// The context meter: how full the Session's context is, with a tick where each earlier compaction
/// happened. Static (no animation of its own); it changes when a reply lands in the JSONL.
struct ContextMeterView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let usage = model.contextUsage {
            ContextMeterBar(usage: usage)
        }
    }
}

struct ContextMeterBar: View {
    @Environment(\.theme) private var theme
    let usage: ContextUsage
    var width: CGFloat = 44

    var body: some View {
        HStack(spacing: theme.spacing.s) {
            ZStack(alignment: .leading) {
                Capsule(style: .continuous).fill(Color.primary.opacity(0.12))
                Capsule(style: .continuous).fill(fill).frame(width: max(width * usage.fraction, 3))
                ForEach(usage.compactions.indices, id: \.self) { i in
                    let x = width * min(Double(usage.compactions[i]) / Double(max(usage.window, 1)), 1)
                    Rectangle().fill(Color.primary.opacity(0.55)).frame(width: 1, height: 8).offset(x: x - 0.5)
                }
            }
            .frame(width: width, height: 4)
            Text(usage.fraction, format: .percent.precision(.fractionLength(0)))
                .font(.ui(.caption)).monospacedDigit().foregroundStyle(.secondary)
        }
        .help(Self.help(usage))
        .accessibilityElement()
        .accessibilityLabel("Context")
        .accessibilityValue(Self.help(usage))
    }

    /// Near the end of the window the bar turns orange: auto-compaction is coming.
    private var fill: Color { let l = UsageLevel(usage.fraction); return l == .neutral ? .secondary : l.fill }

    static func help(_ u: ContextUsage) -> String {
        var s = "\(Int((u.fraction * 100).rounded()))% of context: \(compact(u.tokens)) of \(compact(u.window)) tokens"
        if u.windowIsAssumed { s += " (window assumed; learned after a headless turn)" }
        if !u.compactions.isEmpty {
            s += ". Compacted \(u.compactions.count)×, at " + u.compactions.map(compact).joined(separator: ", ")
        }
        return s
    }

    static func compact(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000).replacingOccurrences(of: ".0M", with: "M")
            : n >= 1000 ? "\(Int((Double(n) / 1000).rounded()))k" : "\(n)"
    }
}
