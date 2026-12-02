import AppCore
import Layouts
import Runners
import SwiftUI

/// Plan usage at the bottom of the sidebar (ADR 0103): the 5-hour and weekly limits as bars with a pace mark
/// (how much of the window has passed), when each resets, and whether use runs under or over pace. A click
/// refreshes them (a free `claude -p /usage`, ADR 0052).
struct PlanUsageCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Button { Task { await model.refreshPlanLimits() } } label: {
                VStack(alignment: .leading, spacing: theme.spacing.m) {
                    HStack {
                        Text("Plan usage")
                        Spacer()
                        if model.refreshingPlanLimits { ProgressView().controlSize(.mini) }
                    }
                    .font(.ui(size: theme.type.uiCaption + 0.5, weight: .medium)).foregroundStyle(.tertiary)  // raw: 11.5 pt caption
                    LimitBar(name: "5-hour limit", window: model.planLimits?.fiveHour, length: 5 * 3600, now: context.date)
                    LimitBar(name: "Weekly limit", window: model.planLimits?.weekly, length: 7 * 86400, now: context.date)
                }
                .padding(.horizontal, theme.spacing.ml).padding(.top, theme.spacing.m + theme.spacing.xxs).padding(.bottom, theme.spacing.ml)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: theme.radius.large, style: .continuous)
                    .fill(theme.surface == .ink ? theme.palette.color(\.content) : Color.primary.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: theme.radius.large, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.05), lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: theme.radius.large, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(model.refreshingPlanLimits)
            .help("Click to refresh the plan limits (no API call).")
        }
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
                    .foregroundStyle(level == .neutral ? AnyShapeStyle(.secondary) : AnyShapeStyle(level.fill))
            }
            .font(.ui(size: theme.type.uiSmall + 0.5))  // raw: the design's 12.5 pt
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    // Ten segments, like the design's ticked track.
                    HStack(spacing: theme.spacing.xxs) {
                        ForEach(0..<10, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 1, style: .continuous).fill(Color.primary.opacity(0.1))
                        }
                    }
                    RoundedRectangle(cornerRadius: theme.spacing.xs, style: .continuous)
                        .fill(level == .neutral ? AnyShapeStyle(Color.primary.opacity(0.8)) : AnyShapeStyle(level.fill))
                        .frame(width: max(0, w * min(used, 1)))
                    if let pace {
                        RoundedRectangle(cornerRadius: 1, style: .continuous).fill(.tertiary)
                            .frame(width: 2, height: geo.size.height + theme.spacing.xs + theme.spacing.xxs)
                            .offset(x: w * pace - 1)
                            .help("\(Int((pace * 100).rounded()))% of the window has passed")
                    }
                }
            }
            .frame(height: theme.spacing.s)
            .clipShape(RoundedRectangle(cornerRadius: theme.spacing.xs, style: .continuous).inset(by: -theme.spacing.xs))
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue(fresh.map { $0.utilization.formatted(.percent.precision(.fractionLength(0))) } ?? "unknown")
            HStack {
                Text(fresh?.resetsAt.map { "Resets " + Self.reset($0, now: now) } ?? (window == nil ? "Not read yet" : "Reset since"))
                Spacer()
                if let pace, let fresh { Text(fresh.utilization <= pace ? "under pace" : "over pace") }
            }
            .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.tertiary)
        }
    }

    /// "21:40" today, else "Mon 09:00".
    static func reset(_ date: Date, now: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}
