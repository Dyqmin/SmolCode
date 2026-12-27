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
            let key = model.planUsageKey, reading = model.usage.limits[key]
            let limits = LimitReading.all(reading, now: context.date), stale = Self.isStale(reading, now: context.date), title = model.planUsageTitle(key)
            Grid(alignment: .leading, horizontalSpacing: theme.spacing.s, verticalSpacing: theme.spacing.s) {
                if model.accounts.hasNoPlan(key) {
                    Text("No plan limits with an API key").font(.ui(size: theme.type.uiSmall)).foregroundStyle(.textSecondary)
                } else {
                    ForEach(limits) { LimitLine(limit: $0, stale: stale) }
                }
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
            .accessibilityLabel(title)
            // The refresh button is in the hover card, which VoiceOver can't open.
            .accessibilityAction(named: "Refresh plan usage") { Task { await model.refreshPlanLimits() } }
            .padding(.horizontal, theme.spacing.s)  // inside the anchor, so the hover card starts at the sidebar's edge
            .hoverCard(isPresented: hover.shown, alignment: .bottom) {
                // The card is a window of its own: it gets the model, theme and appearance here.
                PlanUsageDetails(key: key, title: title, limits: limits, readAt: reading?.observedAt, stale: stale, now: context.date)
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
        return limits.windows.contains { w in w.resetsAt.map { $0 <= now } ?? false }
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
        guard let limits else {
            return [PlanLimits.Window.fiveHours, PlanLimits.Window.week].map { LimitReading(window: nil, length: $0, now: now) }
        }
        return limits.windows.map { LimitReading(window: $0, length: $0.length, now: now) }
    }

    /// The one closest to its end, once that's near: a goal would stop there. Nil: none is.
    static func warning(_ limits: PlanLimits?, now: Date) -> LimitReading? {
        all(limits, now: now).filter { UsageLevel($0.used ?? 0) == .critical }.max { ($0.used ?? 0) < ($1.used ?? 0) }
    }

    init(window: PlanLimits.Window?, length: TimeInterval, now: Date) {
        let (short, name) = Self.names(length)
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

    /// "5h" and "5-hour limit", "Week" and "Weekly limit", "30d" and "30-day limit".
    static func names(_ length: TimeInterval) -> (short: String, name: String) {
        let hours = max(1, Int((length / 3600).rounded()))
        if hours == 168 { return ("Week", "Weekly limit") }
        return hours % 24 == 0 ? ("\(hours / 24)d", "\(hours / 24)-day limit") : ("\(hours)h", "\(hours)-hour limit")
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

/// The hover card of Plan usage (ADR 0207): each limit in full, how old the reading is, and a free refresh
/// (ADR 0052) while it's stale.
struct PlanUsageDetails: View {
    let key: AccountKey
    let title: String
    let limits: [LimitReading]
    let readAt: Date?
    let stale: Bool
    let now: Date
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.ml) {
            HStack(spacing: theme.spacing.s) {
                Text(title).font(.ui(size: theme.type.ui, weight: .medium)).foregroundStyle(.primary).lineLimit(1)
                Spacer()
                if let read = readAt {
                    let age = RelativeTime.ago(read, now: max(now, read))
                    Text(age == "now" ? "Updated just now" : "Updated \(age)")
                        .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textTertiary)
                }
                if model.usage.isRefreshing {
                    ProgressView().controlSize(.mini)
                } else if stale {
                    IconButton(systemImage: "arrow.clockwise",
                               help: "Refresh the plan limits (no API call)",
                               accessibilityLabel: "Refresh plan usage") {
                        Task { await model.refreshPlanLimits() }
                    }
                }
            }
            .frame(height: theme.controls.icon)  // the same height with or without the button
            if model.accounts.hasNoPlan(key) {
                Text("This login pays by use, so it has no limits to show.").font(.ui(size: theme.type.uiSmall)).foregroundStyle(.textSecondary)
            }
            ForEach(model.accounts.hasNoPlan(key) ? [] : limits) { limit in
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

extension AppModel {
    /// "Plan usage · Codex · Work": the harness once there are two, and the Account if it isn't the default.
    func planUsageTitle(_ key: AccountKey) -> String {
        let harness = harnesses.available.count > 1 ? key.harness.name : nil
        return ["Plan usage", harness, key.account.map { _ in accounts.account(key).name }].compactMap { $0 }.joined(separator: " · ")
    }

    /// The limit the Session's plan is about to reach.
    func planWarning(for id: SessionID) -> LimitReading? { LimitReading.warning(usage.limits[driver(of: id).accountKey(of: id)], now: Date()) }

    /// When a plan that has run out can be used again: once every used-up window has reset. With the day, as it's read later too.
    func planResetText(for id: SessionID) -> String? {
        let used = usage.limits[driver(of: id).accountKey(of: id)]?.windows.filter { $0.utilization >= 0.995 } ?? []
        guard let reset = used.compactMap(\.resetsAt).max(), reset > Date() else { return nil }
        return reset.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}
