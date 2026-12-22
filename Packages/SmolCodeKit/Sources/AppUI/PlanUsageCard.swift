import AppCore
import Layouts
import Runners
import SwiftUI

/// Plan usage at the bottom of the sidebar (ADR 0103): the 5-hour and weekly limits as bars with a pace mark
/// (how much of the window has passed), when each resets, and how long until then (ADR 0108). A refresh
/// button (a free `claude -p /usage`, ADR 0052) shows only while the reading is stale.
struct PlanUsageCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(alignment: .leading, spacing: theme.spacing.m) {
                HStack {
                    Text("Plan usage")
                    Spacer()
                    if model.refreshingPlanLimits {
                        ProgressView().controlSize(.mini)
                    } else if PlanUsageCard.isStale(model.planLimits, now: context.date) {
                        IconButton(systemImage: "arrow.clockwise",
                                   help: "Refresh the plan limits (no API call)",
                                   accessibilityLabel: "Refresh plan usage") {
                            Task { await model.refreshPlanLimits() }
                        }
                    }
                }
                .font(.ui(size: theme.type.uiCaption + 0.5, weight: .medium)).foregroundStyle(.textTertiary)  // raw: 11.5 pt caption
                .frame(height: theme.controls.icon)  // the same height with or without the button
                LimitBar(name: "5-hour limit", window: model.planLimits?.fiveHour, length: 5 * 3600, now: context.date)
                LimitBar(name: "Weekly limit", window: model.planLimits?.weekly, length: 7 * 86400, now: context.date)
            }
            .padding(.horizontal, theme.spacing.ml).padding(.top, theme.spacing.s).padding(.bottom, theme.spacing.ml)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.radius.large, style: .continuous)
                .fill(theme.surface == .ink ? theme.palette.color(\.content) : Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: theme.radius.large, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.05), lineWidth: 1))
        }
    }

    /// How old a reading may get before the card offers a refresh.
    static let staleAfter: TimeInterval = 15 * 60

    /// No reading yet, one older than `staleAfter`, or a window whose reset has passed (its share is unknown).
    static func isStale(_ limits: PlanLimits?, now: Date) -> Bool {
        guard let limits else { return true }
        if now.timeIntervalSince(limits.observedAt) > staleAfter { return true }
        return [limits.fiveHour, limits.weekly].contains { w in w?.resetsAt.map { $0 <= now } ?? false }
    }
}

private struct LimitBar: View {
    @Environment(\.theme) private var theme
    let name: String
    let window: PlanLimits.Window?
    /// The window's length, for the pace mark.
    let length: TimeInterval
    let now: Date

    var body: some View {
        let fresh = window.flatMap { w in (w.resetsAt.map { $0 > now } ?? true) ? w : nil }
        let used = fresh?.utilization ?? 0
        let pace = fresh?.resetsAt.map { max(0, min(1, 1 - $0.timeIntervalSince(now) / length)) }
        let level = UsageLevel(used)
        VStack(alignment: .leading, spacing: theme.spacing.xs + theme.spacing.xxs) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).foregroundStyle(.primary)
                Spacer()
                Text(fresh.map { $0.utilization.formatted(.percent.precision(.fractionLength(0))) } ?? "—")
                    .font(.uiMono(size: theme.type.uiSmall))
                    .foregroundStyle(level == .neutral ? AnyShapeStyle(.textSecondary) : AnyShapeStyle(level.fill))
            }
            .font(.ui(size: theme.type.uiSmall + 0.5))  // raw: the design's 12.5 pt
            UsageBar(fraction: used, marks: pace.map { [$0] } ?? [])
                .help(pace.map { "\(Int(($0 * 100).rounded()))% of the window has passed" } ?? "")
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue(fresh.map { $0.utilization.formatted(.percent.precision(.fractionLength(0))) } ?? "unknown")
            HStack {
                Text(fresh?.resetsAt.map { "Resets " + Self.reset($0, now: now) } ?? (window == nil ? "Not read yet" : "Reset since"))
                Spacer()
                if let resets = fresh?.resetsAt { Text(Self.left(until: resets, now: now)).monospacedDigit() }
            }
            .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textTertiary)
        }
    }

    /// Time to the reset, coarse: "2h 14m left", "3d 4h left", "12m left".
    static func left(until date: Date, now: Date) -> String {
        let minutes = max(0, Int(date.timeIntervalSince(now) / 60))
        let (d, h, m) = (minutes / 1440, minutes % 1440 / 60, minutes % 60)
        let span = d > 0 ? "\(d)d \(h)h" : h > 0 ? "\(h)h \(m)m" : "\(max(m, 1))m"
        return span + " left"
    }

    /// "21:40" today, else "Mon 09:00".
    static func reset(_ date: Date, now: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}
