import Layouts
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

/// The Usage card's readouts, one per row (ADR 0057). Static: values change in steps when a reply lands or a
/// minute passes, never animated (principles.md).
struct UsageRowsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @AppStorage(StatusItem.storageKey) private var stored = StatusItem.defaultValue

    var body: some View {
        let items = StatusItem.shown(stored)
        if !items.isEmpty {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(alignment: .leading, spacing: theme.spacing.m) {
                    ForEach(items) { item in row(item, now: context.date) }
                }
            }
            .font(.ui(size: theme.type.uiSmall))
            .monospacedDigit()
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

/// How full a usage bar is, as a color (ADR 0065): neutral at first, amber from 60%, red from 85%.
enum UsageLevel: Equatable {
    case neutral, high, critical

    init(_ fraction: Double) {
        self = fraction >= 0.85 ? .critical : fraction >= 0.6 ? .high : .neutral
    }

    /// The bar's fill; the value text uses it too once it isn't neutral.
    @MainActor var fill: Color {
        switch self {
        case .neutral: Color.primary.opacity(0.55)
        case .high: ThemeColor.needsYou.color
        case .critical: ThemeColor.error.color
        }
    }
}

/// One readout: "Context        17%" over a bar as wide as the card.
struct StatusRowContent: View {
    @Environment(\.theme) private var theme
    let label: String
    let fraction: Double?
    let value: String
    /// nil: the bar isn't a fill level (the cache's time left) and stays neutral.
    var level: UsageLevel? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.xs) {
            HStack(spacing: theme.spacing.s) {
                Text(label).foregroundStyle(Color.cardLabel)
                Spacer(minLength: 4)
                Text(value).fontWeight(.medium)
                    .foregroundStyle(level.map { $0 == .neutral ? AnyShapeStyle(.primary) : AnyShapeStyle($0.fill) } ?? AnyShapeStyle(.primary))
            }
            .lineLimit(1)
            Capsule(style: .continuous).fill(Color.primary.opacity(0.12))
                .overlay(alignment: .leading) {
                    if let fraction {
                        Capsule(style: .continuous).fill((level ?? .neutral).fill)
                            .scaleEffect(x: max(min(fraction, 1), 0.02), anchor: .leading)
                    }
                }
                .frame(height: 3)
        }
    }
}

/// Context: "Context 1M" (the model's window) and the share used. A click opens the CLI's full breakdown
/// (`/context`), starting the Session's process only then; no API call (ADR 0058).
struct ContextStatusRow: View {
    @Environment(AppModel.self) private var model
    let usage: ContextUsage

    var body: some View {
        let label = "\(StatusItem.context.label) \(ContextMeterBar.compact(usage.window).uppercased())"
        Button { Task { await model.showContextReport() } } label: {
            StatusRowContent(label: label, fraction: usage.fraction,
                             value: usage.fraction.formatted(.percent.precision(.fractionLength(0))),
                             level: UsageLevel(usage.fraction))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(ContextMeterBar.help(usage) + ". Click for the breakdown.")
        .accessibilityLabel("Context, \(label)")
        .accessibilityValue(ContextMeterBar.help(usage))
        .accessibilityHint("Shows what fills the context")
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
                             level: UsageLevel(fresh?.utilization ?? 0))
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
