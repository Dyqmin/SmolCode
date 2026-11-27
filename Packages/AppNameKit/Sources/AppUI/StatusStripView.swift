import AppCore
import ReadModel
import Runners
import SwiftUI

/// One thing the status strip next to the composer can show (ADR 0051). Which ones is a setting.
enum StatusItem: String, CaseIterable, Identifiable {
    case context, fiveHour, weekly, cache
    var id: String { rawValue }

    /// The setting's key: the shown items, comma-separated, in `allCases` order.
    static let storageKey = "statusItems"
    static let defaultValue = "context,fiveHour,weekly"

    static func shown(_ stored: String) -> [StatusItem] {
        let set = Set(stored.split(separator: ",").map(String.init))
        return allCases.filter { set.contains($0.rawValue) }
    }

    static func toggled(_ item: StatusItem, on: Bool, in stored: String) -> String {
        var set = Set(shown(stored))
        if on { set.insert(item) } else { set.remove(item) }
        return allCases.filter(set.contains).map(\.rawValue).joined(separator: ",")
    }

    var settingTitle: String {
        switch self {
        case .context: "Context used by the Session"
        case .fiveHour: "Five-hour plan limit"
        case .weekly: "Weekly plan limit"
        case .cache: "Prompt cache time left"
        }
    }

    var label: String {
        switch self {
        case .context: "Context"
        case .fiveHour: "5h"
        case .weekly: "Week"
        case .cache: "Cache"
        }
    }
}

/// The status strip's readouts, one line (ADR 0055, 0056). Static: values change in steps when a reply lands or
/// a minute passes, never animated (principles.md).
struct StatusStripView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @AppStorage(StatusItem.storageKey) private var stored = StatusItem.defaultValue

    var body: some View {
        let items = StatusItem.shown(stored)
        if !items.isEmpty {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                HStack(spacing: 16) {
                    ForEach(items) { item in row(item, now: context.date) }
                }
            }
            .font(.system(size: 11))
            .monospacedDigit()
            .fixedSize()
        }
    }

    @ViewBuilder private func row(_ item: StatusItem, now: Date) -> some View {
        switch item {
        case .context:
            if let usage = model.contextUsage { ContextStatusRow(usage: usage) }
        case .fiveHour:
            LimitRow(item: item, window: model.planLimits?.fiveHour, observedAt: model.planLimits?.observedAt, now: now)
        case .weekly:
            LimitRow(item: item, window: model.planLimits?.weekly, observedAt: model.planLimits?.observedAt, now: now)
        case .cache:
            CacheRow(warmth: model.selectedCacheWarmth, now: now)
        }
    }
}

/// The panel under the text bar: as wide as the text bar, flush with the window's bottom edge, rounded only at
/// the top (ADR 0056). A new Session's folder chip on the left, the readouts on the right.
struct StatusPanel: View {
    let showsFolderChip: SessionID?
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.spacing.s) {
            if let id = showsFolderChip { FolderChip(id: id) }
            Spacer(minLength: 0)
            StatusStripView()
        }
        .padding(.horizontal, 14)
        .padding(.top, 6).padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .floatingGlass(theme, in: UnevenRoundedRectangle(topLeadingRadius: theme.radius.large, bottomLeadingRadius: 0,
                                                         bottomTrailingRadius: 0, topTrailingRadius: theme.radius.large,
                                                         style: .continuous))
    }

    /// Shown when it has something: readouts chosen in Settings, or a folder chip.
    static func isShown(stored: String, folderChip: Bool) -> Bool { folderChip || !StatusItem.shown(stored).isEmpty }
}

/// One readout on a line: "Context 17% ▬".
struct StatusRowContent: View {
    let label: String
    let fraction: Double?
    let value: String
    var warn = false
    static let barWidth: CGFloat = 28

    var body: some View {
        HStack(spacing: 5) {
            Text(label).foregroundStyle(.secondary)
            Text(value).fontWeight(.medium).foregroundStyle(warn ? Color(nsColor: .systemOrange) : .primary)
            ZStack(alignment: .leading) {
                Capsule(style: .continuous).fill(Color.primary.opacity(0.15))
                if let fraction {
                    Capsule(style: .continuous).fill(warn ? Color(nsColor: .systemOrange) : Color.primary.opacity(0.6))
                        .frame(width: max(Self.barWidth * min(fraction, 1), 2))
                }
            }
            .frame(width: Self.barWidth, height: 3)
        }
        .lineLimit(1)
    }
}

/// Context, with a popover: the numbers the JSONL gives, and the CLI's breakdown on request.
struct ContextStatusRow: View {
    @Environment(AppModel.self) private var model
    let usage: ContextUsage
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            StatusRowContent(label: StatusItem.context.label, fraction: usage.fraction,
                             value: usage.fraction.formatted(.percent.precision(.fractionLength(0))),
                             warn: usage.fraction >= 0.85)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(ContextMeterBar.help(usage))
        .accessibilityLabel("Context")
        .accessibilityValue(ContextMeterBar.help(usage))
        .popover(isPresented: $open, arrowEdge: .top) { ContextPopover(usage: usage, close: { open = false }) }
    }
}

struct ContextPopover: View {
    @Environment(AppModel.self) private var model
    let usage: ContextUsage
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(usage.fraction.formatted(.percent.precision(.fractionLength(0)))) of context used")
                .font(.headline)
            ContextMeterBar(usage: usage, width: 220)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow { Text("In context").foregroundStyle(.secondary); Text(usage.tokens.formatted()) }
                GridRow {
                    Text("Window").foregroundStyle(.secondary)
                    Text(usage.window.formatted() + (usage.windowIsAssumed ? " (assumed)" : ""))
                }
                if !usage.compactions.isEmpty {
                    GridRow {
                        Text("Compacted").foregroundStyle(.secondary)
                        Text(usage.compactions.map(ContextMeterBar.compact).joined(separator: ", "))
                    }
                }
            }
            .font(.callout).monospacedDigit()
            Divider()
            Button("Show Breakdown") {
                close()
                Task { await model.showContextReport() }
            }
            .help("What fills the context: messages, tools, MCP servers, memory files. Starts the Session's process if it isn't running; no API call.")
        }
        .padding(14)
        .frame(width: 260)
    }
}

/// A plan limit: account-wide state that every headless turn updates (`rate_limit_event`), and a click
/// refreshes with a one-off `/usage` (no API call; ADR 0052).
struct LimitRow: View {
    @Environment(AppModel.self) private var model
    let item: StatusItem
    let window: PlanLimits.Window?
    let observedAt: Date?
    let now: Date

    var body: some View {
        let fresh = window.flatMap { w in (w.resetsAt.map { $0 > now } ?? true) ? w : nil }
        Button { Task { await model.refreshPlanLimits() } } label: {
            StatusRowContent(label: item.label, fraction: fresh?.utilization,
                             value: model.refreshingPlanLimits ? "…"
                                : fresh.map { $0.utilization.formatted(.percent.precision(.fractionLength(0))) } ?? "–",
                             warn: (fresh?.utilization ?? 0) >= 0.8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.refreshingPlanLimits)
        .help(help(fresh) + " Click to refresh (no API call).")
        .accessibilityLabel(item == .fiveHour ? "Five-hour limit" : "Weekly limit")
        .accessibilityValue(help(fresh))
        .accessibilityHint("Refreshes the plan limits")
    }

    private func help(_ fresh: PlanLimits.Window?) -> String {
        let name = item == .fiveHour ? "Five-hour limit" : "Weekly limit"
        guard let window else { return "\(name): not read yet." }
        guard let fresh else {
            return "\(name): reset \(window.resetsAt?.formatted(date: .omitted, time: .shortened) ?? "") since it was read."
        }
        let resets = fresh.resetsAt.map { ", resets " + $0.formatted(date: item == .weekly ? .abbreviated : .omitted, time: .shortened) } ?? ""
        let asOf = observedAt.map { date -> String in
            let rel = RelativeTime.short(date, now: now)
            return " Read \(rel == "now" ? "just now" : rel + " ago")."
        } ?? ""
        return "\(name): \(Int((fresh.utilization * 100).rounded()))% used\(resets).\(asOf)"
    }
}

/// How long the selected Session's prompt cache stays warm (an estimate, like the Cache ring).
struct CacheRow: View {
    let warmth: CacheWarmth?
    let now: Date

    var body: some View {
        let left = warmth.map { max(0, $0.ttlSeconds - now.timeIntervalSince($0.lastResponse)) } ?? 0
        let value = left <= 0 ? "cold" : left >= 60 ? "\(Int((left / 60).rounded(.up)))m" : "<1m"
        StatusRowContent(label: StatusItem.cache.label, fraction: warmth.map { $0.remaining(at: now) }, value: warmth == nil ? "–" : value)
            .help(warmth.map { w in
                left > 0 ? "Prompt cache warm for about \(value) more of \(w.ttl == .oneHour ? "1 h" : "5 min") (an estimate). A reply now reuses it."
                    : "Prompt cache cold (an estimate): the next reply re-reads the whole context."
            } ?? "No reply yet in this Session.")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Cache")
            .accessibilityValue(value)
    }
}
