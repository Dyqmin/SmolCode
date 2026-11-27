import ReadModel
import SwiftUI

/// One transcript row. Prose at full weight; tool runs as one quiet line until expanded; errors expanded and
/// marked with color and an icon (never color alone).
struct TranscriptRowView: View {
    let row: TranscriptRow
    let content: RowContent
    let expanded: Bool
    /// Step results the user opened, keyed by step index.
    let openSteps: Set<Int>
    let toggle: () -> Void
    let toggleStep: (Int) -> Void

    var body: some View {
        Group {
            switch content {
            case .prompt(let text, _):
                VStack(alignment: .leading, spacing: 4) {
                    Text("You").font(.caption).foregroundStyle(.secondary)
                    Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .combine)

            case .assistant(let blocks, let thinking, let unsupported):
                VStack(alignment: .leading, spacing: 6) {
                    if let thinking {
                        Disclosure(title: "Thinking", systemImage: "brain", expanded: expanded, toggle: toggle) {
                            Text(thinking).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    MarkdownView(blocks: blocks)
                    ForEach(unsupported, id: \.self) { type in
                        Label("Unsupported block “\(type)”", systemImage: "questionmark.square.dashed")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

            case .toolRun(let summary, let steps, let hasError):
                Disclosure(title: summary, systemImage: hasError ? "exclamationmark.triangle.fill" : "wrench.and.screwdriver",
                           tint: hasError ? .red : .secondary, expanded: expanded || hasError, toggle: hasError ? {} : toggle) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(steps.indices, id: \.self) { i in
                            StepView(step: steps[i], open: openSteps.contains(i) != steps[i].isError) { toggleStep(i) }
                        }
                    }
                }

            case .compaction(let trigger, let preTokens):
                HStack(spacing: 8) {
                    VStack { Divider() }
                    Label(compactionLabel(trigger, preTokens), systemImage: "arrow.down.right.and.arrow.up.left")
                        .font(.caption).foregroundStyle(.secondary).fixedSize()
                    VStack { Divider() }
                }
                .accessibilityElement(children: .combine)

            case .compactSummary(let text):
                Disclosure(title: "Summary of the earlier conversation", systemImage: "text.alignleft", expanded: expanded, toggle: toggle) {
                    Text(text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }

            case .unsupported(let type, let raw):
                VStack(alignment: .leading, spacing: 4) {
                    Label("Unsupported line “\(type ?? "no type")”", systemImage: "questionmark.square.dashed").font(.caption)
                    Text(raw).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(6).textSelection(.enabled)
                }

            case .missing:
                Text("This line couldn't be read.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func compactionLabel(_ trigger: String?, _ preTokens: Int?) -> String {
        var parts = ["Conversation compacted"]
        if let trigger { parts.append(trigger) }
        if let preTokens { parts.append("\(preTokens / 1000)k tokens before") }
        return parts.joined(separator: " · ")
    }
}

/// A row that opens space for its content on demand.
struct Disclosure<Content: View>: View {
    var title: String
    var systemImage: String
    var tint: Color = .secondary
    var expanded: Bool
    var toggle: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.caption2).rotationEffect(.degrees(expanded ? 90 : 0))
                    Image(systemName: systemImage).foregroundStyle(tint)
                    Text(title).foregroundStyle(tint == .secondary ? .secondary : tint).lineLimit(1)
                }
                .font(.callout)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "expanded" : "collapsed")
            if expanded { content().padding(.leading, 18) }
        }
    }
}

/// One tool call: its name and key input; the result is laid out only when expanded.
struct StepView: View {
    let step: RowContent.StepContent
    /// Errors start open; a toggle flips that.
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(step.name).font(.callout.weight(.medium))
                Text(step.detail).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary).lineLimit(2)
                if step.isError { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).accessibilityLabel("failed") }
                Spacer(minLength: 0)
                if step.result != nil {
                    Button(open ? "Hide result" : "Show result", action: toggle).buttonStyle(.link).font(.caption)
                }
            }
            if open, let result = step.result {
                Text(result)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(step.isError ? .red : .secondary)
                    .lineLimit(40)
                    .textSelection(.enabled)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}
