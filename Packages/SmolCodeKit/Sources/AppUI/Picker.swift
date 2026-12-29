import Layouts
import SwiftUI

/// One row of the Picker. Every Picker use (commands, prompt history, Workspaces, breadcrumb segments)
/// maps its data into these (glossary: Picker).
public struct PickerEntry: Identifiable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var subtitle: String?
    /// Right-aligned label (source, scope, count).
    public var detail: String?
    public var symbol: String?
    /// Extra text matched by the filter but not shown.
    public var keywords: String = ""
    /// A short kind shown as a pill on the trailing edge ("built-in", "skill"; ADR 0093).
    public var badge: String?
    /// Commands: a monospaced title with the subtitle on the same line (ADR 0093).
    public var inline = false
    /// The current choice, marked at the row's end.
    public var chosen = false
    /// A heading over the first row that has it (a new Session's branches).
    public var section: String?

    public init(id: String, title: String, subtitle: String? = nil, detail: String? = nil, symbol: String? = nil, keywords: String = "",
                badge: String? = nil, inline: Bool = false, chosen: Bool = false) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.symbol = symbol
        self.keywords = keywords
        self.badge = badge
        self.inline = inline
        self.chosen = chosen
    }
}

/// Subsequence fuzzy matching with bonuses for word starts and contiguous runs. Case-insensitive.
public enum FuzzyMatcher {
    /// nil when `query` isn't a subsequence of `text`. Higher is better. Two passes: earliest matches, and
    /// matches that prefer word starts ("sr" → **s**ecurity-**r**eview); the better one counts.
    public static func score(_ query: String, in text: String) -> Int? {
        let q = Array(query.lowercased())
        guard !q.isEmpty else { return 0 }
        let lowered = text.lowercased()
        // Most texts don't match: a look at the bytes says so before the characters are split (a letter or digit
        // can only match itself).
        if q.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            var bytes = lowered.utf8.makeIterator()
            for c in q { while true { guard let b = bytes.next() else { return nil }; if b == c.asciiValue { break } } }
        }
        let t = Array(lowered)
        let starts = t.indices.map { $0 == 0 || !(t[$0 - 1].isLetter || t[$0 - 1].isNumber) }
        let scores = [false, true].compactMap { preferWordStarts in pass(q, t, starts, preferWordStarts) }
        guard let best = scores.max() else { return nil }
        return best + (t.starts(with: q) ? 10 : 0) - t.count / 8   // prefer prefixes and shorter texts
    }

    private static func pass(_ q: [Character], _ t: [Character], _ starts: [Bool], _ preferWordStarts: Bool) -> Int? {
        var score = 0
        var i = 0
        var previous = -2
        for c in q {
            guard let first = t[i...].firstIndex(of: c) else { return nil }
            var pick = first
            if preferWordStarts, !starts[first], first != previous + 1,
               let ws = t[first...].indices.first(where: { t[$0] == c && starts[$0] }) {
                pick = ws
            }
            score += 1 + (pick == previous + 1 ? 4 : 0) + (starts[pick] ? 6 : 0)
            previous = pick
            i = pick + 1
        }
        return score
    }

    /// Recently used first (when the query is empty or ties), then fuzzy score, then the source order.
    public static func rank(_ entries: [PickerEntry], query: String, recency: [String: Date] = [:]) -> [PickerEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let scored = entries.enumerated().compactMap { index, e -> (PickerEntry, Int, Date, Int)? in
            let s = trimmed.isEmpty ? 0 : max(score(trimmed, in: e.title) ?? -1, (score(trimmed, in: e.keywords).map { $0 - 5 }) ?? -1)
            guard trimmed.isEmpty || s >= 0 else { return nil }
            return (e, s, recency[e.id] ?? .distantPast, index)
        }
        return scored.sorted { a, b in
            if trimmed.isEmpty, a.2 != b.2 { return a.2 > b.2 }
            if a.1 != b.1 { return a.1 > b.1 }
            if a.2 != b.2 { return a.2 > b.2 }
            return a.3 < b.3
        }.map(\.0)
    }
}

/// State of one Picker presentation: the query, the ranked rows, the highlighted row.
@MainActor @Observable
public final class PickerModel {
    public var query = "" { didSet { if search == nil || query != oldValue { refresh() } } }
    public private(set) var rows: [PickerEntry] = []
    /// False until a searching source's first rows are in.
    public private(set) var isLoaded = true
    public var highlighted = 0
    public let placeholder: String

    @ObservationIgnored private let source: @MainActor () -> [PickerEntry]
    @ObservationIgnored private let recency: @MainActor () -> [String: Date]
    /// Changes the ranked rows of a query: adds what the query itself offers ("Create …"), keeps a row last.
    @ObservationIgnored private let arrange: @MainActor (String, [PickerEntry]) -> [PickerEntry]
    @ObservationIgnored let onChoose: @MainActor (PickerEntry) -> Void
    /// A data source that does its own matching (prompt history runs FTS5); replaces fuzzy ranking. It returns the work,
    /// which runs off the main actor: the last rows stay until it's done, and Return and the arrow keys wait for it.
    @ObservationIgnored private var search: (@MainActor (String) -> @Sendable () async -> [PickerEntry])?
    @ObservationIgnored private let latest = LatestQuery<[PickerEntry]>()
    @ObservationIgnored private var movesWhenReady = 0
    @ObservationIgnored private var choosesWhenReady = false
    /// Tab (prompt history: switch scope, ADR 0093). Gets the highlighted row, if any.
    @ObservationIgnored var onTab: (@MainActor (PickerEntry?) -> Void)?


    /// A Picker over a searching source: the work `search(query)` returns gives the rows, already ranked.
    public convenience init(placeholder: String,
                            search: @escaping @MainActor (String) -> @Sendable () async -> [PickerEntry],
                            onChoose: @escaping @MainActor (PickerEntry) -> Void,
                            onTab: (@MainActor (PickerEntry?) -> Void)? = nil) {
        self.init(placeholder: placeholder, source: { [] }, onChoose: onChoose)
        self.search = search
        self.onTab = onTab
        isLoaded = false
        refresh()
    }

    public func tabHighlighted() -> Bool {
        guard let onTab else { return false }
        onTab(rows.indices.contains(highlighted) ? rows[highlighted] : nil)
        return true
    }


    public init(placeholder: String,
                source: @escaping @MainActor () -> [PickerEntry],
                recency: @escaping @MainActor () -> [String: Date] = { [:] },
                arrange: @escaping @MainActor (String, [PickerEntry]) -> [PickerEntry] = { $1 },
                onChoose: @escaping @MainActor (PickerEntry) -> Void) {
        self.placeholder = placeholder
        self.source = source
        self.recency = recency
        self.arrange = arrange
        self.onChoose = onChoose
        refresh()
    }

    public func refresh() {
        guard let search else { show(arrange(query, FuzzyMatcher.rank(source(), query: query, recency: recency()))); return }
        movesWhenReady = 0
        choosesWhenReady = false
        latest.run(search(query)) { [weak self] rows in
            guard let self else { return }
            show(rows)
            isLoaded = true
            if movesWhenReady != 0 { move(movesWhenReady) }
            movesWhenReady = 0
            if choosesWhenReady { chooseHighlighted() }
            choosesWhenReady = false
        }
    }

    /// Returns once the rows are the current query's (tests).
    func settled() async { await latest.settled() }

    /// It closes: a Return still waiting for its rows chooses nothing.
    func cancel() { latest.cancel() }

    private func show(_ rows: [PickerEntry]) {
        self.rows = rows
        highlighted = min(highlighted, max(rows.count - 1, 0))
        if !query.isEmpty { highlighted = 0 }
    }

    /// Starts at the current choice instead of the first row.
    func highlightChosen() {
        if let index = rows.firstIndex(where: \.chosen) { highlighted = index }
    }

    public func move(_ delta: Int) {
        guard !latest.isPending else { movesWhenReady += delta; return }
        guard !rows.isEmpty else { return }
        highlighted = ((highlighted + delta) % rows.count + rows.count) % rows.count
    }

    public func chooseHighlighted() {
        guard !latest.isPending else { choosesWhenReady = true; return }
        guard rows.indices.contains(highlighted) else { return }
        onChoose(rows[highlighted])
    }
}

extension PickerModel {
    /// A click: the row on screen, whatever query it belongs to.
    func choose(at index: Int) {
        guard rows.indices.contains(index) else { return }
        highlighted = index
        onChoose(rows[index])
    }
}

/// The single Picker component: a search field over a ranked list. ↑/↓ move, Return chooses, Esc closes.
public struct PickerView: View {
    @Bindable var model: PickerModel
    var onClose: () -> Void
    /// Beside the search field (prompt history's scope button).
    var accessory: AnyView?
    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme

    public init(model: PickerModel, onClose: @escaping () -> Void, accessory: AnyView? = nil) {
        self.model = model
        self.onClose = onClose
        self.accessory = accessory
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: theme.spacing.s) {
                PickerField(model: model, onClose: onClose)
                    .font(.ui(size: theme.type.ui + 1))  // raw: the search text a step above rows
                    .focused($focused)
                if let accessory { accessory }
            }
            .padding(.leading, theme.spacing.l).padding(.trailing, theme.spacing.s)
            .frame(minHeight: theme.controls.bar + theme.spacing.xl)
            Hairline()
            PickerListView(model: model)
        }
        .onAppear { focused = true }
        // Tab: the field's own focus handling takes it before `onKeyPress` (ADR 0101).
        .background { if model.onTab != nil { TabKeyMonitor { model.tabHighlighted() } } }
        // A popover opened by a click doesn't take the keyboard by itself: without this the field shows no
        // cursor and keys (Esc!) still go to the composer behind it.
        .background(TakesKeyboard { focused = true })
    }
}

/// A Picker's search field and its keys, without a look of its own.
struct PickerField: View {
    @Bindable var model: PickerModel
    let onClose: () -> Void

    var body: some View {
        TextField(model.placeholder, text: $model.query)
            .textFieldStyle(.plain)
            .onKeyPress(.upArrow) { model.move(-1); return .handled }
            .onKeyPress(.downArrow) { model.move(1); return .handled }
            .onKeyPress(.return) { model.chooseHighlighted(); return .handled }
            .onKeyPress(.escape) { onClose(); return .handled }
            .accessibilityLabel(model.placeholder)
    }
}

/// Makes its window key once it's in one, then calls `then` (to focus a field). For popovers, whose window
/// doesn't become key when opened by a click.
struct TakesKeyboard: NSViewRepresentable {
    var then: () -> Void

    func makeNSView(context: Context) -> NSView { Probe(then: then) }
    func updateNSView(_ view: NSView, context: Context) {}

    final class Probe: NSView {
        let then: () -> Void
        init(then: @escaping () -> Void) {
            self.then = then
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            // Next turn of the run loop: the popover's window is ordered in by then.
            Task { @MainActor [weak self] in
                guard let self, let window = self.window, !window.isKeyWindow else { self?.then(); return }
                window.makeKey()
                self.then()
            }
        }
    }
}

/// The Picker's ranked list on its own, for callers that drive the query from their own field (the `/`
/// Picker filters on the composer's text).
public struct PickerListView: View {
    @Environment(\.theme) private var theme
    @Bindable var model: PickerModel
    public init(model: PickerModel) { self.model = model }

    public var body: some View {
            // A plain scroll view, not a List: rows sit directly on the glass, and the highlight is a wash
            // concentric with the Picker's corners (18 − 8 padding = 10).
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: theme.spacing.xxs) {
                        ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                            PickerRow(entry: row, highlighted: index == model.highlighted)
                                .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
                                .frame(minHeight: theme.controls.bar + theme.spacing.s)
                                .background {
                                    RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
                                        .fill(index == model.highlighted ? AnyShapeStyle(Color.primary.opacity(0.1)) : AnyShapeStyle(.clear))
                                }
                                .id(row.id)
                                .contentShape(Rectangle())
                                .onTapGesture { model.choose(at: index) }
                        }
                    }
                    .padding(.horizontal, theme.spacing.s)
                }
                // Margins, not padding: scrolling to the highlighted row keeps them (ADR 0101).
                .contentMargins(.vertical, theme.spacing.s, for: .scrollContent)
                .scrollIndicators(.never)
                .onChange(of: model.highlighted) { _, i in
                    if model.rows.indices.contains(i) { proxy.scrollTo(model.rows[i].id) }
                }
            }
            .overlay {
                if model.rows.isEmpty, model.isLoaded { Text("No matches").foregroundStyle(.textSecondary) }
            }
    }
}

private struct PickerRow: View {
    @Environment(\.theme) private var theme
    var entry: PickerEntry
    var highlighted: Bool

    var body: some View {
        HStack(spacing: theme.spacing.m) {
            if let symbol = entry.symbol {
                Image(systemName: symbol).foregroundStyle(highlighted ? AnyShapeStyle(.primary) : AnyShapeStyle(.textSecondary))
                    .frame(width: 18)
            }
            if entry.inline {
                Text(entry.title).font(.uiMono(size: theme.type.ui - 0.5)).foregroundStyle(.primary).lineLimit(1).fixedSize()  // raw: mono reads larger
                if let subtitle = entry.subtitle {
                    Text(subtitle).font(.ui(size: theme.type.ui - 0.5)).foregroundStyle(.textSecondary).lineLimit(1)  // raw: matches the name
                }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title).lineLimit(1).foregroundStyle(highlighted ? .textPrimary : .textSecondary)
                    if let subtitle = entry.subtitle {
                        Text(subtitle).font(.ui(.caption)).foregroundStyle(.textSecondary).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 8)
            if let detail = entry.detail { Text(detail).font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textTertiary).lineLimit(1) }
            if let badge = entry.badge {
                Text(badge).font(.ui(size: theme.type.uiCaption, weight: .medium)).foregroundStyle(.textSecondary)
                    .padding(.horizontal, theme.spacing.s + theme.spacing.xxs).padding(.vertical, theme.spacing.xxs + 1)
                    .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.05)))
                    .fixedSize()
            }
            if entry.chosen { ChosenMark().accessibilityLabel("current") }
        }
        .font(.ui(size: theme.type.ui + 0.5))  // raw: popover rows a half step above chrome text
        .padding(.vertical, theme.spacing.xxs)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}

/// Calls `action` for Tab (no modifiers) pressed in its window, and swallows it, while it's in the view tree.
/// For fields where Tab would otherwise move the keyboard focus (prompt history, Session search).
struct TabKeyMonitor: NSViewRepresentable {
    var action: () -> Bool

    func makeNSView(context: Context) -> Probe { Probe(action: action) }
    func updateNSView(_ view: Probe, context: Context) { view.action = action }

    final class Probe: NSView {
        var action: () -> Bool
        private var monitor: Any?

        init(action: @escaping () -> Bool) {
            self.action = action
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window, event.keyCode == 48,
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]).isEmpty
                else { return event }
                return MainActor.assumeIsolated { self.action() } ? nil : event
            }
        }
    }
}

