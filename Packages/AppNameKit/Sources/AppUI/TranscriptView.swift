import AppKit
import Layouts
import ReadModel
import SwiftUI

/// The transcript component: `NSTableView` with cell reuse, rows rendered by SwiftUI inside reused hosting
/// cells (principles.md, "Native feel"). Only visible rows are decoded.
struct TranscriptView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let transcript = model.transcript {
            // Reading `generation` here (not in updateNSView, which Observation doesn't track) re-runs
            // updateNSView whenever the outline changes.
            TranscriptTable(transcript: transcript, generation: transcript.generation, theme: .default,
                            reduceMotion: model.motion.reduceMotion) { offset in
                model.markSeen(transcript.sessionID, upTo: offset)
            }
                .id(transcript.sessionID)
        } else {
            ContentUnavailableView("Select a Session", systemImage: "sidebar.left")
        }
    }
}

struct TranscriptTable: NSViewRepresentable {
    let transcript: TranscriptModel
    let generation: Int
    let theme: Theme
    let reduceMotion: Bool
    /// Called when the end of the transcript is visible in the key window.
    let onSeenEnd: (ByteOffset) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(transcript: transcript) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.headerView = nil
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.usesAutomaticRowHeights = false
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.gridStyleMask = []
        let column = NSTableColumn(identifier: .init("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.setAccessibilityLabel("Transcript")

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = true
        context.coordinator.table = table
        context.coordinator.onSeenEnd = onSeenEnd
        context.coordinator.reload(scrollToEnd: true)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.theme = theme
        c.reduceMotion = reduceMotion
        c.onSeenEnd = onSeenEnd
        if c.generation != generation { c.reload(scrollToEnd: c.isAtEnd) }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let transcript: TranscriptModel
        weak var table: NSTableView?
        var generation = -1
        var theme = Theme.default
        var reduceMotion = false
        /// Measured heights at `measuredWidth`, keyed by row id and its expansion state.
        private var heights: [String: CGFloat] = [:]
        private var measuredWidth: CGFloat = 0
        private var pendingHeightRows = IndexSet()
        private let sizer = NSHostingController(rootView: AnyView(EmptyView()))
        static let estimatedHeight: CGFloat = 44

        init(transcript: TranscriptModel) { self.transcript = transcript }

        private func key(_ r: TranscriptRow) -> String {
            "\(r.id)|\(transcript.expanded.contains(r.id))|\((transcript.toggledSteps[r.id] ?? []).sorted())"
        }

        private func rowView(_ r: TranscriptRow) -> some View {
            TranscriptRowView(row: r, content: transcript.content(for: r), expanded: transcript.expanded.contains(r.id),
                              openSteps: transcript.toggledSteps[r.id] ?? [],
                              toggle: { [weak self] in self?.toggle(r) { $0.toggle(r) } },
                              toggleStep: { [weak self] i in self?.toggle(r) { $0.toggleStep(r, i) } })
                .id(r.id)
        }

        /// Height of the row's SwiftUI view at the column width (wrapping included).
        private func measure(_ r: TranscriptRow, width: CGFloat) -> CGFloat {
            sizer.rootView = AnyView(rowView(r))
            return ceil(sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        }

        private var columnWidth: CGFloat { table?.tableColumns.first?.width ?? 600 }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            let width = columnWidth
            if abs(width - measuredWidth) > 0.5 { heights.removeAll(); measuredWidth = width }
            let r = transcript.rows[row]
            if let h = heights[key(r)] { return h }
            // Undecoded rows get an estimate; the real height is measured when the row is shown.
            guard transcript.isDecoded(r) else { return Self.estimatedHeight }
            let h = max(measure(r, width: width), 1)
            heights[key(r)] = h
            return h
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            guard let table else { return }
            heights.removeAll()
            measuredWidth = columnWidth
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<transcript.rows.count))
        }

        var isAtEnd: Bool {
            guard let table, let clip = table.enclosingScrollView?.contentView else { return true }
            return clip.bounds.maxY >= table.bounds.height - 40
        }

        func reload(scrollToEnd: Bool) {
            guard let table else { return }
            let old = generation
            generation = transcript.generation
            heights.removeAll()
            table.reloadData()
            if scrollToEnd || old == -1, transcript.rows.count > 0 {
                table.scrollRowToVisible(transcript.rows.count - 1)
                DispatchQueue.main.async { [weak self] in self?.scrolled() }
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { transcript.rows.count }

        var onSeenEnd: ((ByteOffset) -> Void)?

        /// lastSeenOffset advances only when the end is actually on screen in the key window (read-model.md).
        @objc func scrolled() {
            guard isAtEnd, table?.window?.isKeyWindow == true, generation == transcript.generation else { return }
            onSeenEnd?(transcript.readOffset)
        }

        private func flushHeights() {
            guard let table, !pendingHeightRows.isEmpty else { return }
            let rows = pendingHeightRows.filteredIndexSet { $0 < transcript.rows.count }
            pendingHeightRows.removeAll()
            let pinnedToEnd = isAtEnd
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged: rows)
            }
            if pinnedToEnd, transcript.rows.count > 0 { table.scrollRowToVisible(transcript.rows.count - 1) }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let id = NSUserInterfaceItemIdentifier("TranscriptCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? HostingCell) ?? HostingCell(identifier: id)
            let r = transcript.rows[row]
            cell.set(rowView(r))
            if heights[key(r)] == nil {
                // It was laid out with the estimate: measure now and fix the height after this pass.
                heights[key(r)] = max(measure(r, width: columnWidth), 1)
                pendingHeightRows.insert(row)
                DispatchQueue.main.async { [weak self] in self?.flushHeights() }
            }
            return cell
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        private func toggle(_ row: TranscriptRow, _ change: (TranscriptModel) -> Void) {
            change(transcript)
            heights.removeValue(forKey: key(row))
            guard let table, let index = transcript.rows.firstIndex(of: row) else { return }
            let indexes = IndexSet(integer: index)
            // Height changes run with the one spring, or instantly under Reduce Motion (layouts.md).
            if let spring = theme.spring.caAnimation(keyPath: "bounds", reduceMotion: reduceMotion) {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = spring.settlingDuration
                    ctx.allowsImplicitAnimation = true
                    table.reloadData(forRowIndexes: indexes, columnIndexes: [0])
                    table.noteHeightOfRows(withIndexesChanged: indexes)
                }
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    table.reloadData(forRowIndexes: indexes, columnIndexes: [0])
                    table.noteHeightOfRows(withIndexesChanged: indexes)
                }
            }
        }
    }
}

/// A reusable table cell hosting one SwiftUI row view.
final class HostingCell: NSTableCellView {
    private let host = NSHostingView(rootView: AnyView(EmptyView()))

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        host.translatesAutoresizingMaskIntoConstraints = false
        host.sizingOptions = [.intrinsicContentSize]
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func set<V: View>(_ view: V) { host.rootView = AnyView(view) }
}

