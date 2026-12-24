import AppCore
import Layouts
import Runners
import SwiftUI

/// Plan usage at the bottom of the sidebar (ADR 0103): one line per limit (ADR 0207) with its bar, a pace mark (how
/// much of the window has passed), the share used and the time until it resets. Hovering it opens
/// `PlanUsageDetails` beside the sidebar.
struct PlanUsageCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var hover = HoverCardState()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let limits = LimitReading.all(model.planLimits, now: context.date)
            Grid(alignment: .leading, horizontalSpacing: theme.spacing.s, verticalSpacing: theme.spacing.s) {
                ForEach(limits) { LimitLine(limit: $0, stale: Self.isStale(model.planLimits, now: context.date)) }
            }
            .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.radius.large, style: .continuous)
                .fill(theme.surface == .ink ? theme.palette.color(\.content) : Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: theme.radius.large, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.05), lineWidth: 1))
            .contentShape(Rectangle())
            .onHover { hover.overAnchor($0) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Plan usage")
            // The refresh button is in the hover card, which VoiceOver can't open.
            .accessibilityAction(named: "Refresh plan usage") { Task { await model.refreshPlanLimits() } }
            .padding(.horizontal, theme.spacing.s)  // inside the anchor, so the hover card starts at the sidebar's edge
            .hoverCard(isPresented: hover.shown, alignment: .bottom) {
                // The card is a window of its own: it gets the model, theme and appearance here.
                PlanUsageDetails(limits: limits, now: context.date)
                    .onHover { hover.overCard($0) }
                    .environment(model)
                    .environment(\.theme, theme).environment(\.colorScheme, colorScheme).themedText(theme)
            }
        }
    }

    /// How old a reading may get before the hover card offers a refresh.
    static let staleAfter: TimeInterval = 15 * 60

    /// No reading yet, one older than `staleAfter`, or a window whose reset has passed (its share is unknown).
    static func isStale(_ limits: PlanLimits?, now: Date) -> Bool {
        guard let limits else { return true }
        if now.timeIntervalSince(limits.observedAt) > staleAfter { return true }
        return [limits.fiveHour, limits.weekly].contains { w in w?.resetsAt.map { $0 <= now } ?? false }
    }
}

/// One limit as the card and its hover card show it.
struct LimitReading: Identifiable {
    /// "5h", in the sidebar.
    let short: String
    /// "5-hour limit", in the hover card.
    let name: String
    /// Nil without a reading, or once the window has reset since.
    let used: Double?
    let resetsAt: Date?
    /// The share of the window that has passed.
    let pace: Double?
    /// "4h 23m".
    let left: String?
    /// "Resets 21:40", or why there's no share.
    let reset: String

    var id: String { short }
    var share: String { used?.formatted(.percent.precision(.fractionLength(0))) ?? "—" }

    static func all(_ limits: PlanLimits?, now: Date) -> [LimitReading] {
        [LimitReading(short: "5h", name: "5-hour limit", window: limits?.fiveHour, length: 5 * 3600, now: now),
         LimitReading(short: "Week", name: "Weekly limit", window: limits?.weekly, length: 7 * 86400, now: now)]
    }

    init(short: String, name: String, window: PlanLimits.Window?, length: TimeInterval, now: Date) {
        let fresh = window.flatMap { w in (w.resetsAt.map { $0 > now } ?? true) ? w : nil }
        self.short = short
        self.name = name
        used = fresh?.utilization
        resetsAt = fresh?.resetsAt
        pace = resetsAt.map { max(0, min(1, 1 - $0.timeIntervalSince(now) / length)) }
        left = resetsAt.map { Self.left(until: $0, now: now) }
        reset = if let resetsAt { "Resets " + Self.reset(resetsAt, now: now) }
            else if window == nil { "Not read yet" }
            else if fresh == nil { "Reset since the last reading" }
            else { "Reset time unknown" }
    }

    /// Time to the reset, coarse: "2h 14m", "3d 4h", "12m".
    static func left(until date: Date, now: Date) -> String {
        let minutes = max(0, Int(date.timeIntervalSince(now) / 60))
        let (d, h, m) = (minutes / 1440, minutes % 1440 / 60, minutes % 60)
        return d > 0 ? "\(d)d \(h)h" : h > 0 ? "\(h)h \(m)m" : "\(max(m, 1))m"
    }

    /// "21:40" today, else "Mon 09:00".
    static func reset(_ date: Date, now: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}

/// "5h ━━|━━━━ 1% 4h 23m": a row of the sidebar card's grid. A stale share is quieter.
private struct LimitLine: View {
    let limit: LimitReading
    let stale: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let level = UsageLevel(limit.used ?? 0)
        GridRow {
            Text(limit.short).foregroundStyle(.textSecondary).fixedSize()
                .accessibilityLabel(limit.name)
                .accessibilityValue([limit.used == nil ? "unknown" : "\(limit.share) used", limit.left.map { "\($0) left" }]
                    .compactMap { $0 }.joined(separator: ", "))
            UsageBar(fraction: limit.used ?? 0, marks: limit.pace.map { [$0] } ?? [])
                .accessibilityHidden(true)
            Text(limit.share)
                .foregroundStyle(level != .neutral ? AnyShapeStyle(level.fill)
                                 : stale ? AnyShapeStyle(.textTertiary) : AnyShapeStyle(.primary))
                .fixedSize().gridColumnAlignment(.trailing)
                .accessibilityHidden(true)
            Text(limit.left ?? "").foregroundStyle(.textTertiary)
                .fixedSize().gridColumnAlignment(.trailing)
                .accessibilityHidden(true)
        }
        .font(.ui(size: theme.type.uiSmall)).monospacedDigit()
    }
}

/// The hover card of Plan usage (ADR 0207): each limit in full, how old the reading is, and a refresh (a free
/// `claude -p /usage`, ADR 0052) while it's stale.
struct PlanUsageDetails: View {
    let limits: [LimitReading]
    let now: Date
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.ml) {
            HStack(spacing: theme.spacing.s) {
                Text("Plan usage").font(.ui(size: theme.type.ui, weight: .medium)).foregroundStyle(.primary)
                Spacer()
                if let read = model.planLimits?.observedAt {
                    let age = RelativeTime.ago(read, now: max(now, read))
                    Text(age == "now" ? "Updated just now" : "Updated \(age)")
                        .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textTertiary)
                }
                if model.refreshingPlanLimits {
                    ProgressView().controlSize(.mini)
                } else if PlanUsageCard.isStale(model.planLimits, now: now) {
                    IconButton(systemImage: "arrow.clockwise",
                               help: "Refresh the plan limits (no API call)",
                               accessibilityLabel: "Refresh plan usage") {
                        Task { await model.refreshPlanLimits() }
                    }
                }
            }
            .frame(height: theme.controls.icon)  // the same height with or without the button
            ForEach(limits) { limit in
                let level = UsageLevel(limit.used ?? 0)
                VStack(alignment: .leading, spacing: theme.spacing.xs + theme.spacing.xxs) {
                    HStack {
                        Text(limit.name).foregroundStyle(.primary)
                        Spacer()
                        Text(limit.used == nil ? limit.share : "\(limit.share) used")
                            .foregroundStyle(level == .neutral ? AnyShapeStyle(.textSecondary) : AnyShapeStyle(level.fill))
                    }
                    .font(.ui(size: theme.type.ui))
                    UsageBar(fraction: limit.used ?? 0, marks: limit.pace.map { [$0] } ?? [])
                    HStack {
                        Text([limit.reset, limit.left.map { "\($0) left" }].compactMap { $0 }.joined(separator: " · "))
                        Spacer()
                        // What the mark on the bar stands for.
                        if let pace = limit.pace {
                            Text("\(pace.formatted(.percent.precision(.fractionLength(0)))) of time passed")
                        }
                    }
                    .font(.ui(size: theme.type.uiSmall)).foregroundStyle(.textTertiary)
                }
                .monospacedDigit().lineLimit(1)
            }
        }
        .padding(theme.spacing.ml)
        .frame(width: 352)  // raw: as wide as the PR hover card
        .raisedPanel(theme, shadow: false)
    }
}
