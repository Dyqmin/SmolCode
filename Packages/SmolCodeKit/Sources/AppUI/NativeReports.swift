import AppCore
import Layouts
import SwiftUI

/// A built-in's answer, shown as a native view (M2 step 32).
enum NativeReport: Identifiable {
    case context(JSONValue)
    case usage(String)
    var id: String { switch self { case .context: "context"; case .usage: "usage" } }
}

/// `/context` as a native view: the CLI's own breakdown (`get_context_usage`) as a bar and a table.
struct ContextReportView: View {
    @Environment(\.theme) private var theme
    let report: JSONValue
    @Environment(\.dismiss) private var dismiss

    private struct Category: Identifiable {
        let id: String, name: String, tokens: Int, kind: String
    }

    private var categories: [Category] {
        (report["categories"]?.arrayValue ?? []).compactMap { c in
            guard let name = c["name"]?.stringValue, let tokens = c["tokens"]?.doubleValue else { return nil }
            return Category(id: c["id"]?.stringValue ?? name, name: name, tokens: Int(tokens), kind: c["kind"]?.stringValue ?? "used")
        }
    }

    private var total: Int { Int(report["totalTokens"]?.doubleValue ?? 0) }
    private var max: Int { Int(report["maxTokens"]?.doubleValue ?? 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.ml) {
            HStack(alignment: .firstTextBaseline) {
                Text("Context").font(.ui(.title3).weight(.semibold))
                Text(report["model"]?.stringValue ?? "").foregroundStyle(.textSecondary)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }.buttonStyle(.washCircle).keyboardShortcut(.cancelAction)
            }
            Text("\(ContextMeterBar.compact(total)) of \(ContextMeterBar.compact(max)) tokens (\(Int(report["percentage"]?.doubleValue ?? 0))%)")
                .font(.ui(.headline)).monospacedDigit()
            bar
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(categories) { c in
                    GridRow {
                        Circle().fill(color(c)).frame(width: 8, height: 8)
                        Text(c.name)
                        Text(ContextMeterBar.compact(c.tokens)).monospacedDigit().foregroundStyle(.textSecondary)
                            .gridColumnAlignment(.trailing)
                        Text(c.kind == "deferred" ? "loaded on demand" : c.kind == "buffer" ? "kept free for compaction" : "")
                            .font(.ui(.caption)).foregroundStyle(.textTertiary)
                    }
                }
            }
            if let threshold = report["autoCompactThreshold"]?.doubleValue, report["isAutoCompactEnabled"]?.boolValue == true {
                Text("Auto-compacts at \(ContextMeterBar.compact(Int(threshold))) tokens.").font(.ui(.callout)).foregroundStyle(.textSecondary)
            }
            Text("From Claude Code's own count for this app's process of the Session. Another app (the desktop app, a terminal) loads other tools and MCP servers, so its split differs; the total is the same conversation.")
                .font(.ui(.caption)).foregroundStyle(.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(theme.spacing.xl)
        .frame(width: 480)
    }

    /// Used categories as a stacked bar over the whole window; deferred tools aren't in context.
    private var bar: some View {
        GeometryReader { geo in
            HStack(spacing: 1) {
                ForEach(categories.filter { $0.kind != "deferred" }) { c in
                    Rectangle().fill(color(c))
                        .frame(width: Swift.max(1, geo.size.width * CGFloat(c.tokens) / CGFloat(Swift.max(max, 1))))
                }
            }
        }
        .frame(height: 10)
        .clipShape(Capsule(style: .continuous))
        .accessibilityHidden(true)
    }

    private func color(_ c: Category) -> Color {
        switch c.kind {
        case "free": Color.primary.opacity(0.08)
        case "buffer": Color.primary.opacity(0.2)
        case "deferred": Color.primary.opacity(0.3)
        default:
            switch c.id {
            case "messages": ThemeColor.accent.color
            case "system_prompt": Color(nsColor: .systemPurple)
            case "system_tools": Color(nsColor: .systemTeal)
            case "skills": Color(nsColor: .systemOrange)
            case "custom_agents": Color(nsColor: .systemPink)
            case "memory_files": Color(nsColor: .systemGreen)
            default: Color(nsColor: .systemBlue)
            }
        }
    }
}

/// `/usage` as a native view: the CLI's reply text (plan limits and what used them), as Markdown.
struct UsageReportView: View {
    @Environment(\.theme) private var theme
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.m) {
            HStack {
                Text("Usage").font(.ui(.title3).weight(.semibold))
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }.buttonStyle(.washCircle).keyboardShortcut(.cancelAction)
            }
            ScrollView {
                MarkdownView(blocks: MarkdownBlocks.parse(text.replacingOccurrences(of: "\n", with: "  \n")))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("From Claude Code (/usage). It makes no API call.").font(.ui(.caption)).foregroundStyle(.textTertiary)
        }
        .padding(theme.spacing.xl)
        .frame(width: 520, height: 460)
    }
}

/// `/model` with no argument: the Picker over the CLI's model names.
struct ModelPickerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picker: PickerModel?

    var body: some View {
        Group { if let picker { PickerView(model: picker, onClose: { dismiss() }).frame(width: 380, height: 360) } }
            .onAppear {
                let current = model.selectedSessionID.flatMap { model.driver(of: $0).pickedModel($0) }
                picker = PickerModel(placeholder: "Switch model", source: {
                    ClaudeDriver.modelChoices.map { PickerEntry(id: $0.name, title: $0.name, subtitle: $0.summary,
                                                            symbol: "cpu", chosen: $0.name == (current ?? "default")) }
                }, onChoose: { entry in
                    dismiss()
                    Task { await model.switchModel(to: entry.id) }
                })
            }
    }
}
