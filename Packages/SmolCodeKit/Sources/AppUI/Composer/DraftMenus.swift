import AppCore
import AppKit
import Git
import Layouts
import SwiftUI

/// The menus of a new Session's environment card. Each hangs from its row, over the rest of the card (ADR 0199).
enum DraftMenuKind: Hashable { case folder, branch }

// MARK: Rows

/// A new Session's folder, changeable until the first prompt (ADR 0047).
struct FolderRow: View {
    @Environment(AppModel.self) private var model
    let id: SessionID
    @Binding var menu: DraftMenuKind?

    var body: some View {
        let folder = model.drafts[id]?.folder
        DraftMenuRow(kind: .folder, symbol: folder == nil ? "folder.badge.questionmark" : "folder", menu: $menu) {
            Text(folder?.lastPathComponent ?? "No folder").foregroundStyle(.textPrimary)
        }
        .help(folder.map { "Works in \($0.path)" } ?? "No folder: \(model.agentName(id)) works in a scratch folder of its own")
    }
}

/// A new Session's branch (ADR 0060): the checked-out one, another, or a new one. Applied at the first prompt. Shown only
/// when the folder is in git.
struct BranchRow: View {
    @Environment(AppModel.self) private var model
    let id: SessionID
    @Binding var menu: DraftMenuKind?

    var body: some View {
        let draft = model.drafts[id]
        let branch = draft?.branch ?? draft?.repo?.currentBranch ?? "Detached"
        DraftMenuRow(kind: .branch, symbol: "arrow.triangle.branch", menu: $menu) {
            title(branch, base: draft?.base, worktree: draft?.worktree == true).foregroundStyle(.textPrimary)
        }
        .help(draft?.worktree == true ? "The branch the worktree is made from"
              : "The branch \(model.agentName(id)) works on. Another branch is checked out at the first message.")
    }

    private func title(_ branch: String, base: String?, worktree: Bool) -> Text {
        if let base { return Text("\(quiet("New branch "))\(Text(branch))\(quiet(" from \(base)"))") }
        return worktree ? Text("\(quiet("New branch from "))\(Text(branch))") : Text(branch)
    }

    private func quiet(_ text: String) -> Text { Text(text).foregroundStyle(.textSecondary) }
}

/// Whether a new Session works in a worktree of its own instead of the folder (ADR 0060).
struct DraftWorktreeRow: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    let id: SessionID

    var body: some View {
        let draft = model.drafts[id], on = draft?.worktree == true
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: CardRowButtonStyle.gap(theme)) {
                CardIcon(symbol: "square.on.square")
                Toggle(isOn: Binding(get: { on }, set: { on in
                    // The card and what's around it make room together.
                    withAnimation(theme.spring.animation(reduceMotion: reduceMotion)) { model.drafts.setWorktree(on, for: id) }
                })) {
                    Text("Worktree").foregroundStyle(.textPrimary).frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).controlSize(.small)
            }
            .frame(height: theme.controls.bar + theme.spacing.xxs)
            if on {
                Text("Works in a copy. \(draft?.folder?.lastPathComponent ?? "The folder") stays on its branch.")
                    .font(.ui(size: theme.type.uiSmall)).foregroundStyle(.textSecondary)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, theme.spacing.ml + CardRowButtonStyle.gap(theme)).padding(.bottom, theme.spacing.xs)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, CardRowButtonStyle.inset(theme))
    }
}

/// A row that opens its menu, and tells `DraftMenus` where it is.
private struct DraftMenuRow<Label: View>: View {
    @Environment(\.theme) private var theme
    let kind: DraftMenuKind
    let symbol: String
    @Binding var menu: DraftMenuKind?
    @ViewBuilder let label: Label

    var body: some View {
        Button { menu = menu == kind ? nil : kind } label: {
            CardIcon(symbol: symbol)
            HStack(spacing: theme.spacing.s) {
                label.contentTransition(.identity)  // another choice replaces the text at once; only the layout moves
                    .lineSpacing(theme.spacing.xs).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.down").font(.ui(size: theme.type.glyph, weight: .semibold))
            }
        }
        .buttonStyle(CardRowButtonStyle(fill: true, selected: menu == kind, wraps: true))
        .anchorPreference(key: DraftMenuAnchors.self, value: .bounds) { [kind: $0] }
    }
}

private struct DraftMenuAnchors: PreferenceKey {
    static let defaultValue: [DraftMenuKind: Anchor<CGRect>] = [:]
    static func reduce(value: inout [DraftMenuKind: Anchor<CGRect>], nextValue: () -> [DraftMenuKind: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

// MARK: The open menu

/// Draws the open menu under its row, as wide as the card, over the new Session's screen. A click elsewhere closes it.
struct DraftMenus: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    let id: SessionID
    @Binding var menu: DraftMenuKind?
    /// What the composer covers of the screen: the menu ends above it.
    let bottom: CGFloat
    @State private var region = ClickRegion()

    private static let height: CGFloat = 372
    private static let leastHeight: CGFloat = 160

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(DraftMenuAnchors.self) { anchors in
            GeometryReader { proxy in
                ForEach(Array(anchors.keys), id: \.self) { kind in
                    if let anchor = anchors[kind] { place(kind, under: proxy[anchor], in: proxy.size.height) }
                }
            }
        }
        .onChange(of: menu) { _, menu in
            if menu == nil { region.stop() } else { region.watch { self.menu = nil } }
        }
        .onDisappear { region.stop() }
    }

    /// Always there, so an opening menu grows out of its row and a closing one goes back to it.
    @ViewBuilder private func place(_ kind: DraftMenuKind, under row: CGRect, in screen: CGFloat) -> some View {
        let top = row.maxY + theme.spacing.xs
        let height = max(Self.leastHeight, min(Self.height, screen - bottom - theme.spacing.s - top))
        ZStack(alignment: .top) {
            if menu == kind {
                Group {
                    switch kind {
                    case .folder: FolderMenu(model: model, id: id, height: height, close: close)
                    case .branch: BranchMenu(model: model, id: id, height: height, close: close)
                    }
                }
                .background { ClickRegion.Marker(region: region) }
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            }
        }
        .frame(width: EnvironmentCardContent.draftWidth, alignment: .top)
        .offset(x: row.minX - theme.spacing.s, y: top)
        .animation(theme.spring.animation(reduceMotion: reduceMotion), value: menu)
        if menu == kind {
            // The row belongs to the region: a click there closes the menu itself.
            ClickRegion.Marker(region: region).allowsHitTesting(false)
                .frame(width: row.width, height: row.height).offset(x: row.minX, y: row.minY)
        }
    }

    /// Chosen or Esc: the keyboard goes back to the composer. After a click elsewhere it goes where that click puts it.
    private func close() {
        menu = nil
        model.composer.requestFocus()
    }
}

/// Recent folders, any folder by its path or from the open panel, or no folder.
private struct FolderMenu: View {
    let model: AppModel
    let id: SessionID
    let height: CGFloat
    let close: () -> Void
    @State private var picker: PickerModel?

    private static let noFolder = "\u{1}none"

    var body: some View {
        ZStack {
            if let picker {
                DraftMenu(model: picker, height: height, footer: Self.noFolder, alignsMarks: true, onClose: close) {
                    Button(action: openPanel) { Image(systemName: "folder.badge.plus") }
                        .buttonStyle(.plain).foregroundStyle(.textSecondary)
                        .help("Open Folder…").accessibilityLabel("Open Folder…")
                }
            }
        }
        .onAppear {
            let current = model.drafts[id]?.folder?.path
            var paths = model.drafts.folderChoices(in: model.workspaces.currentID)
            if let current, !paths.contains(current) { paths.insert(current, at: 0) }  // preselected, never picked
            let folders = Self.entries(paths, current: current)
            let none = PickerEntry(id: Self.noFolder, title: "No folder", detail: "uses a scratch folder", chosen: current == nil)
            let picker = PickerModel(placeholder: "Find a folder or paste a path", source: { folders },
                                     arrange: { Self.arrange($1, query: $0, current: current, none: none) }) { entry in
                close()
                // The card changes at once: a branch row on its way out would show the new folder's branch.
                model.setDraftFolder(entry.id == Self.noFolder ? nil : URL(fileURLWithPath: entry.id), for: id)
            }
            picker.highlightChosen()
            withTransaction(\.disablesAnimations, true) { self.picker = picker }  // it's in the menu from the first frame
        }
    }

    /// Where a folder is, is said only for those that share their name.
    static func entries(_ paths: [String], current: String?) -> [PickerEntry] {
        let names = Dictionary(paths.map { (URL(fileURLWithPath: $0).lastPathComponent, 1) }, uniquingKeysWith: +)
        return paths.map { path in
            let name = URL(fileURLWithPath: path).lastPathComponent
            return PickerEntry(id: path, title: name, detail: names[name, default: 0] > 1 ? parent(of: path) : nil,
                               keywords: path, chosen: path == current)
        }
    }

    private static func parent(of path: String) -> String {
        ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
    }

    private static func arrange(_ rows: [PickerEntry], query: String, current: String?, none: PickerEntry) -> [PickerEntry] {
        var rows = rows
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let path = DraftStore.folder(typed: text)?.path {
            rows.removeAll { $0.id == path }
            rows.insert(PickerEntry(id: path, title: URL(fileURLWithPath: path).lastPathComponent, detail: parent(of: path),
                                    chosen: path == current), at: 0)
        }
        if text.isEmpty || none.title.localizedCaseInsensitiveContains(text) { rows.append(none) }
        return rows
    }

    private func openPanel() {
        close()
        // Not modal, and after the click is over: a modal panel run from inside a SwiftUI action could leave the app
        // spinning (the freeze reported on 2026-11-27).
        DispatchQueue.main.async {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.prompt = "Choose"
            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                MainActor.assumeIsolated { model.setDraftFolder(url, for: id) }
            }
        }
    }
}

/// The repo's branches, the checked-out one first, and a new one named after the search.
private struct BranchMenu: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: AppModel
    let id: SessionID
    let height: CGFloat
    let close: () -> Void
    @State private var picker: PickerModel?
    @State private var note: String?
    @State private var branches = Branches()

    /// What git said, for the rows; only the checked-out one until then.
    @MainActor private final class Branches {
        var names: [String] = []
        var base: String?
    }

    private static let create = "\u{1}create "

    var body: some View {
        ZStack {
            if let picker { DraftMenu(model: picker, height: height, note: note, onClose: close) { EmptyView() } }
        }
        .onAppear {
            branches.names = (model.drafts[id]?.repo?.currentBranch).map { [$0] } ?? []
            let picker = PickerModel(placeholder: "Find or create a branch", source: { entries(branches.names) },
                                     arrange: { Self.arrange($1, query: $0, names: branches.names, base: branches.base) }) { entry in
                close()
                let worktree = model.drafts[id]?.worktree ?? false
                withAnimation(theme.spring.animation(reduceMotion: reduceMotion)) {
                    if entry.id.hasPrefix(Self.create) {
                        model.drafts.setBranch(String(entry.id.dropFirst(Self.create.count)), from: branches.base, worktree: worktree, for: id)
                    } else {
                        model.drafts.setBranch(entry.id, worktree: worktree, for: id)
                    }
                }
            }
            picker.highlightChosen()
            withTransaction(\.disablesAnimations, true) { self.picker = picker }  // it's in the menu from the first frame
        }
        .task {
            guard let repo = model.drafts[id]?.repo else { return }
            do {
                branches.names = try await repo.branches()
                branches.base = repo.defaultBranch(among: branches.names)
                note = branches.names.isEmpty ? "No branches yet" : "No matches"
                picker?.refresh()
                if picker?.query.isEmpty == true { picker?.highlightChosen() }
            } catch {
                note = "Couldn't list branches: \(error)"
            }
        }
    }

    private func entries(_ names: [String]) -> [PickerEntry] {
        let draft = model.drafts[id]
        let head = draft?.repo?.currentBranch
        let chosen = draft?.branch ?? head
        return (names.filter { $0 == head } + names.filter { $0 != head }).map { name in
            var entry = PickerEntry(id: name, title: name, chosen: name == chosen)
            entry.section = name == head ? "Checked out in \(draft?.folder?.lastPathComponent ?? "the folder")" : "Recent"
            return entry
        }
    }

    private static func arrange(_ rows: [PickerEntry], query: String, names: [String], base: String?) -> [PickerEntry] {
        guard !query.allSatisfy(\.isWhitespace) else { return rows }
        var rows = rows
        for i in rows.indices { rows[i].section = nil }
        // Branches are files: on this Mac's disk two that differ only in case are one.
        if let base, !names.isEmpty, let name = GitRepo.branchName(from: query),
           !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            rows.append(PickerEntry(id: create + name, title: "Create \(name)", detail: "from \(base)"))
        }
        return rows
    }
}

// MARK: The menu's look

/// A Picker as a menu of the card: its search and rows line up with the card's, and it's only as tall as its rows need.
private struct DraftMenu<Accessory: View>: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @State private var rowsHeight: CGFloat?
    @Bindable var model: PickerModel
    let height: CGFloat
    /// Said in place of rows. Nil: nothing yet.
    var note: String? = "No matches"
    /// The row that stays below the list, if it's there.
    var footer: String?
    /// Keeps the room of the check mark in every row, so what's before it lines up.
    var alignsMarks = false
    let onClose: () -> Void
    @ViewBuilder let accessory: Accessory

    private var rowHeight: CGFloat { theme.controls.bar + theme.spacing.xs }
    private var searchHeight: CGFloat { theme.controls.bar + theme.spacing.ml }
    private var footerHeight: CGFloat { rowHeight + 2 * theme.spacing.s }

    var body: some View {
        let rows = Array(model.rows.enumerated())
        let pinned = rows.last.flatMap { $0.element.id == footer ? $0 : nil }
        let listed = pinned == nil ? rows : rows.dropLast()
        VStack(spacing: 0) {
            HStack(spacing: CardRowButtonStyle.gap(theme)) {
                CardIcon(symbol: "magnifyingglass")
                PickerField(model: model, onClose: onClose).focused($focused)
                accessory
            }
            .padding(.horizontal, theme.spacing.s + CardRowButtonStyle.inset(theme))
            .frame(height: searchHeight)
            Hairline()
            if !listed.isEmpty {
                list(Array(listed), room: height - searchHeight - (pinned == nil ? 0 : footerHeight))
            } else if let note {
                Text(note).foregroundStyle(.textSecondary).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, theme.spacing.s + CardRowButtonStyle.inset(theme)).padding(.vertical, theme.spacing.m)
            }
            if let pinned {
                Hairline()
                row(pinned.element, at: pinned.offset).padding(theme.spacing.s)
            }
        }
        .font(.ui(size: theme.type.ui + 0.5))  // raw: popover rows a half step above chrome text
        .contentShape(Rectangle())
        .clipShape(RoundedRectangle(cornerRadius: theme.radius.large, style: .continuous))
        .raisedPanel(theme)
        .onAppear { focused = true }
        .accessibilityElement(children: .contain)
    }

    private func list(_ rows: [(offset: Int, element: PickerEntry)], room: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows, id: \.element.id) { index, entry in
                        VStack(alignment: .leading, spacing: 0) {
                            if let section = entry.section, index == 0 || model.rows[index - 1].section != section {
                                Text(section).font(.ui(size: theme.type.uiSmall)).foregroundStyle(.textSecondary)
                                    .lineLimit(1).truncationMode(.middle)
                                    .padding(.horizontal, CardRowButtonStyle.inset(theme)).padding(.vertical, theme.spacing.xs)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            row(entry, at: index)
                        }
                        .id(entry.id)
                    }
                }
                .padding(theme.spacing.s)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    // Room first: the menu grows and shrinks to its rows, but opens at their height.
                    withAnimation(rowsHeight == nil ? nil : theme.spring.animation(reduceMotion: reduceMotion)) { rowsHeight = height }
                }
            }
            .frame(height: min(room, rowsHeight ?? CGFloat(rows.count) * rowHeight + 2 * theme.spacing.s))
            .onAppear { scroll(proxy, to: model.highlighted) }
            .onChange(of: model.highlighted) { _, index in scroll(proxy, to: index) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to index: Int) {
        if model.rows.indices.contains(index) { proxy.scrollTo(model.rows[index].id) }
    }

    private func row(_ entry: PickerEntry, at index: Int) -> some View {
        DraftMenuEntry(entry: entry, highlighted: index == model.highlighted, alignsMark: alignsMarks, height: rowHeight) {
            model.choose(at: index)
        }
    }
}

private struct DraftMenuEntry: View {
    @Environment(\.theme) private var theme
    let entry: PickerEntry
    let highlighted: Bool
    let alignsMark: Bool
    let height: CGFloat
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: theme.spacing.s) {
                Text(entry.title).foregroundStyle(.textPrimary).lineSpacing(theme.spacing.xs)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let detail = entry.detail {
                    Text(detail).font(.ui(size: theme.type.uiSmall)).foregroundStyle(.textSecondary).lineLimit(1).truncationMode(.middle)
                }
                if entry.chosen || alignsMark {
                    ChosenMark().opacity(entry.chosen ? 1 : 0).accessibilityHidden(!entry.chosen).accessibilityLabel("current")
                }
            }
            .padding(.horizontal, CardRowButtonStyle.inset(theme)).padding(.vertical, theme.spacing.xs)
            .frame(minHeight: height)
            .background(RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
                .fill(Color.primary.opacity(highlighted ? Wash.on : hovering ? Wash.hover : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}
