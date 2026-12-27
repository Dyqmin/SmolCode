import AppCore
import Diagnostics
import Layouts
import Processes
import ReadModel
import SessionIndex
import SwiftUI

/// The sidebar: Workspace › Section › Session, plus the Unsorted inbox (workspaces.md).
struct SessionListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    /// Whether the pointer is over the list: its scroll bar flashes when it enters, like `PanelScrollView`'s.
    @State private var hovering = false

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
        if !model.sidebar.workspaces.isEmpty {
            WorkspaceCard().padding(.horizontal, theme.spacing.s).padding(.top, theme.spacing.s).padding(.bottom, theme.spacing.xs)
        }
        // Selection is drawn by the rows in the app's accent (ADR 0065): the List's own highlight always uses the
        // system accent and ignores `.tint`. Clicks select; the arrow keys move through the visible rows.
        List {
            ForEach(model.shownSections) { section in
                // An ordinary row, not a `Section` header: the List gives a header's cell its own gap and margins and
                // clips what reaches past them, so its highlight couldn't match the rows'.
                SectionHeader(section: section.record, followsRows: model.followsOpenSection(section.id))
                    .dropDestination(for: String.self) { ids, _ in model.drop(ids, onto: section.id) }
                if model.showsRows(of: section.id) {
                    // Rows are identified by `sessionID`, the selection's type: List ignores a `.tag` whose
                    // type differs from the ForEach identity, and clicks then select nothing (macOS 27.2).
                    ForEach(model.families(section.sessions), id: \.session.sessionID) { family in
                        FamilyRows(family: family, sectionID: section.id)
                    }
                    if section.sessions.isEmpty {
                        Text(section.record.kind == .custom ? "Drag Sessions here" : "No Sessions yet")
                            .font(.ui(.caption)).foregroundStyle(theme.textColor(.tertiary))
                            .dropDestination(for: String.self) { ids, _ in model.drop(ids, onto: section.id) }
                    }
                }
            }
            // With nothing selected the main area offers this (`TranscriptView`): one button at a time.
            if model.sidebar.workspaces.isEmpty, model.selectedSessionID != nil {
                Section {
                    Button("New Workspace…") { model.workspaceEditor = .create }.buttonStyle(.wash)
                        .padding(.vertical, theme.spacing.xs)
                }
            }
        }
        .listStyle(.sidebar)
        .scrollIndicatorsFlash(trigger: hovering)
        .onHover { if $0 != hovering { hovering = $0 } }
        .themedText(theme)
        .onMoveCommand { direction in
            guard direction == .up || direction == .down else { return }
            let ids = model.visibleSidebarSessionIDs
            guard !ids.isEmpty else { return }
            let current = model.selectedSessionID.flatMap { ids.firstIndex(of: $0) }
            let next = current.map { direction == .up ? max($0 - 1, 0) : min($0 + 1, ids.count - 1) }
                ?? (direction == .up ? ids.count - 1 : 0)
            model.select(ids[next])
        }
        // While a Section is dragged (ADR 0209) the folded list moves, and the lifted header floats over it.
        .padding(.top, model.sectionReorder.inset)
        .background(ViewAnchor { model.sectionReorder.area = $0 })
        .clipped()
        .overlay(alignment: .top) { LiftedSectionHeader() }
        .onAppear { model.connectSectionReorder() }
        .onChange(of: model.currentWorkspaceID) { model.sectionReorder.reset() }
        // A fresh list per Workspace: reusing the outline's rows across a switch left headers and rows at
        // stale positions and indents.
        .id(model.currentWorkspaceID)
        .scrollContentBackground(theme.surface == .ink ? .hidden : .automatic)
        .overlay {
            if model.indexing && model.sidebar.unsortedCount == 0 && model.sidebar.sections.isEmpty {
                ProgressView("Indexing…")
            }
        }
        PlanUsageCard().padding(.top, theme.spacing.s).padding(.bottom, theme.spacing.m)
        }
        // Ink: the sidebar is its own shade, a step above the window (ADR 0065).
        .background { if theme.surface == .ink { theme.palette.color(\.sidebar).ignoresSafeArea() } }
    }
}

/// A Session and, indented under it, its forks (ADR 0039) and the nested Sessions it started (ADR 0205), shown and hidden by the chevron
/// after its title. Expanded by default, like the desktop app; a collapsed family opens when one of its forks
/// is selected.
struct FamilyRows: View {
    @Environment(AppModel.self) private var model
    var family: SessionFamily
    /// The Section the rows sit in, for drag and drop (nil in Unsorted).
    var sectionID: Int64?

    var body: some View {
        let expanded = model.forksExpanded(family)
        row(SessionRow(session: family.session, forkCount: family.forks.count, childCount: family.children.count,
                       forksExpanded: expanded) {
            model.noteSidebarToggle()
            model.setForksExpanded(family.session.sessionID, !expanded)
        }, family.session)
        if expanded {
            ForEach(family.forks, id: \.sessionID) { row(SessionRow(session: $0, isFork: true), $0) }
            ForEach(family.children, id: \.sessionID) { row(SessionRow(session: $0, isNested: true), $0) }
        }
    }

    @ViewBuilder private func row(_ r: SessionRow, _ s: SessionSummary) -> some View {
        if let sectionID {
            r.draggable(s.id).dropDestination(for: String.self) { ids, _ in model.drop(ids, onto: sectionID) }
        } else {
            r.draggable(s.id)
        }
    }
}

extension AppModel {
    /// A collapsed family opens while one of its forks is selected.
    func forksExpanded(_ family: SessionFamily) -> Bool {
        !forksCollapsed.contains(family.session.sessionID) || family.members.contains { $0.sessionID == selectedSessionID }
    }

    /// The Sections in the order the sidebar shows: while one is dragged, with it where it would land.
    var shownSections: [SidebarSnapshot.Section] {
        guard sectionReorder.isActive else { return sidebar.sections }
        let shown = sectionReorder.order.compactMap { id in sidebar.sections.first { $0.id == id } }
        return shown.count == sidebar.sections.count ? shown : sidebar.sections
    }

    /// Not collapsed, nor folded while a Section is dragged.
    func showsRows(of section: Int64) -> Bool {
        !sectionsCollapsed.contains(section) && !sectionReorder.folded.contains(section)
    }

    /// Whether the Section above this one shows its rows.
    func followsOpenSection(_ id: Int64) -> Bool {
        let sections = shownSections
        guard let i = sections.firstIndex(where: { $0.id == id }), i > 0 else { return false }
        return showsRows(of: sections[i - 1].id)
    }

    func connectSectionReorder() {
        sectionReorder.current = { [weak self] in self?.sidebar.sections.map(\.id) ?? [] }
        sectionReorder.commit = { [weak self] id, target in self?.moveSection(id, toPlaceOf: target) }
        sectionReorder.willReopen = { [weak self] in self?.noteSidebarToggle() }
        sectionReorder.row = { [weak self] id in
            guard let self, let index = sidebar.sections.firstIndex(where: { $0.id == id }) else { return nil }
            return sidebar.sections[..<index].reduce(0) { $0 + 1 + self.rowCount(of: $1) }
        }
    }

    /// The list rows under a Section's header.
    private func rowCount(of section: SidebarSnapshot.Section) -> Int {
        guard !sectionsCollapsed.contains(section.id) else { return 0 }
        guard !section.sessions.isEmpty else { return 1 }  // an empty one says so in a row
        return families(section.sessions).reduce(0) { $0 + 1 + (forksExpanded($1) ? $1.members.count : 0) }
    }

    /// Call before a click shows or hides sidebar rows.
    func noteSidebarToggle() { sidebarToggle = (NSEvent.mouseLocation, Date()) }

    /// Rows were just shown or hidden and the pointer hasn't moved since. After a second it no longer matters: rows
    /// that scroll under a still pointer are hovered.
    var sidebarRowsJustToggled: Bool {
        guard let sidebarToggle else { return false }
        return sidebarToggle.pointer == NSEvent.mouseLocation && Date().timeIntervalSince(sidebarToggle.at) < 1
    }

    /// The Sessions the sidebar shows, top to bottom (for the arrow keys).
    var visibleSidebarSessionIDs: [SessionID] {
        sidebar.sections.filter { !sectionsCollapsed.contains($0.id) }.flatMap { section in
            families(section.sessions).flatMap { family in
                [family.session.sessionID] + (forksExpanded(family) ? family.members.map(\.sessionID) : [])
            }
        }
    }
}

/// The header being dragged, over the list: solid, so what it passes doesn't show through.
private struct LiftedSectionHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let id = model.sectionReorder.lifted, let section = model.sidebar.sections.first(where: { $0.id == id }) {
            Card(name: section.record.name)
        }
    }

    private struct Card: View {
        let name: String
        @Environment(AppModel.self) private var model
        @Environment(\.theme) private var theme
        @State private var up = false

        var body: some View {
            // Its fill and shadow are gone when it lands, and the row in the list takes over unnoticed.
            let raised = up && !model.sectionReorder.landing
            let shape = RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
            SectionName(name: name, expanded: false)
                .foregroundStyle(theme.textColor(.primary))
                .background {
                    shape.fill(theme.surface == .ink ? theme.palette.color(\.raised) : Color(nsColor: .windowBackgroundColor))
                        .overlay(shape.fill(theme.textColor(.primary).opacity(Wash.on)))  // `raised` is close to the sidebar's shade
                        .overlay(shape.strokeBorder(Ink.raisedEdge(theme), lineWidth: 1))
                        .shadow(color: .black.opacity(theme.isDarkInk ? 0.4 : 0.14), radius: theme.spacing.s, y: theme.spacing.xxs)
                        .opacity(raised ? 1 : 0)
                }
                .padding(.horizontal, theme.spacing.s)
                .offset(y: model.sectionReorder.top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onAppear { withAnimation(.easeOut(duration: 0.12)) { up = true } }
        }
    }
}

/// A Section header's name and chevron, as tall as the header.
private struct SectionName: View {
    let name: String
    let expanded: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.spacing.xs) {
            Text(name).font(.ui(size: theme.type.uiSmall, weight: .medium)).lineLimit(1)
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.ui(size: theme.type.uiCaption - 1, weight: .semibold))  // raw: a step under the name
        }
        .padding(.leading, theme.spacing.s)
        .frame(maxWidth: .infinity, minHeight: theme.controls.bar, alignment: .leading)
    }
}

struct SessionRow: View {
    /// ", 2 pull requests, open" for the row's accessibility label.
    static func pullRequestsLabel(_ prs: [PullRequestsModel.Item]) -> String {
        guard !prs.isEmpty else { return "" }
        let look = PullRequestLook.summary(prs)
        let count = prs.count == 1 ? "pull request" : "\(prs.count) pull requests"
        return look == .unknown ? ", \(count)" : ", \(count), \(look.label.lowercased())"
    }

    /// "2 forks", "1 nested Session", "1 fork and 2 nested Sessions".
    static func membersLabel(_ forks: Int, _ children: Int) -> String {
        [forks > 0 ? "\(forks) fork\(forks == 1 ? "" : "s")" : nil,
         children > 0 ? "\(children) nested Session\(children == 1 ? "" : "s")" : nil].compactMap { $0 }.joined(separator: " and ")
    }

    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    var session: SessionSummary
    /// Forks listed under this Session, whether they show, and what the chevron does; and whether this row is
    /// itself a fork (indented under its original).
    var forkCount = 0
    var childCount = 0
    var forksExpanded = true
    var toggleForks: () -> Void = {}
    var isFork = false
    /// Started by the Session it's under (ADR 0205).
    var isNested = false
    @State private var hovering = false

    var body: some View {
        let state = model.attention(of: session.sessionID)
        let selected = model.selectedSessionID == session.sessionID
        let prs = model.pullRequests.bySession[session.id] ?? []
        SessionRowLabel(title: session.displayName, harness: session.harness, lastActivity: session.lastActivityAt, state: state,
                        warmth: CacheWarmth.from(
                            ttl: session.cacheTTL, lastResponse: session.lastResponseAt,
                            usage: session.lastUsageJSON.flatMap { try? JSONDecoder().decode(Usage.self, from: Data($0.utf8)) }),
                        pullRequests: prs, selected: selected, forkCount: forkCount, childCount: childCount, forksExpanded: forksExpanded,
                        toggleForks: toggleForks)
        .font(.ui(size: theme.type.ui + 0.5))  // raw: rows a half step above chrome text
        .foregroundStyle(selected ? theme.palette.color(\.onSelection) : theme.textColor(.primary))
        .padding(.leading, isFork || isNested ? theme.spacing.ml : 0)
        .padding(.vertical, theme.spacing.xs + theme.spacing.xxs / 2)  // raw: plus the gap around the fill
        .contentShape(Rectangle())
        .onTapGesture { model.select(session.sessionID) }
        // Rows that appear slide past the pointer that opened them, which counts as a hover and never ends: only a
        // pointer that moved since counts. Continuous, so its next move is seen even if it's still "inside".
        .onContinuousHover { phase in
            let over = if case .active = phase { !model.sidebarRowsJustToggled } else { false }
            if hovering != over { hovering = over }
        }
        .help(Self.tooltip(state: state, session: session))
        // The selected row is filled with `palette.selection` (ADRs 0090, 0097); the List's own highlight ignores
        // `.tint`. Hover is a faint wash, and lifts the selected fill a little, like the desktop app (ADR 0108).
        .listRowBackground(RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
            .fill(selected ? AnyShapeStyle(theme.palette.color(\.selection).opacity(hovering ? 0.88 : 1))
                           : AnyShapeStyle(theme.textColor(.primary).opacity(hovering ? Wash.hover : 0)))
            .padding(.horizontal, theme.spacing.s)
            .padding(.vertical, theme.spacing.xxs / 2))  // raw: a 2 pt gap between neighbouring fills
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(session.displayName), \(session.harness.name), \(state.label)\(isFork ? ", fork" : isNested ? ", nested Session" : forkCount + childCount > 0 ? ", " + Self.membersLabel(forkCount, childCount) : "")"
                            + (session.lastActivityAt.map { ", \(RelativeTime.ago($0))" } ?? "") + Self.pullRequestsLabel(prs))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.select(session.sessionID) }
        .contextMenu {
            Button("Rename Session…", systemImage: "pencil") { model.startRenaming(session.sessionID) }
            Button("Fork Session", systemImage: "arrow.triangle.branch") { model.forkSession(session.sessionID) }
            Divider()
            FolderActions(folder: model.cwd(of: session.sessionID))
            Divider()
            Menu("Move to") {
                ForEach(model.sidebar.sections) { section in
                    Button(section.record.name) { model.moveSession(session.sessionID, toSection: section.id) }
                }
            }
            if let ws = model.currentWorkspace {
                Button("Remove from “\(ws.name)”") { model.removeFromWorkspace(session.sessionID) }
                    .help("It goes back to Unsorted; Import Session… brings it back")
            }
            Divider()
            Button("Re-sort by Recent Activity") { model.resort() }
        }
    }
}

extension SessionRow {
    /// The row's tooltip: the Attention state and when it was last active, then the last turn's recap (ADR 0144),
    /// which the row's one line has no room for.
    static func tooltip(state: AttentionState, session: SessionSummary) -> String {
        let head = session.lastActivityAt.map { "\(state.label) · last active \($0.formatted(date: .abbreviated, time: .shortened))" }
            ?? state.label
        guard let recap = session.nextStepRecap, !recap.isEmpty else { return head }
        return head + "\n\n" + recap
    }
}

/// A Session row's two lines: the title with the forks chevron at the end; under it, how long ago the Session was
/// last active and, at the end, its pull requests and the Attention dot with its cache ring.
struct SessionRowLabel: View {
    let title: String
    let harness: Harness
    let lastActivity: Date?
    let state: AttentionState
    let warmth: CacheWarmth?
    let pullRequests: [PullRequestsModel.Item]
    var selected = false
    var forkCount = 0
    var childCount = 0
    var forksExpanded = true
    var toggleForks: () -> Void = {}
    @Environment(\.theme) private var theme

    var body: some View {
        let muted = selected ? theme.palette.color(\.onSelection).opacity(Palette.mutedOnSelection) : theme.textColor(.secondary)
        VStack(alignment: .leading, spacing: theme.spacing.xxs) {
            HStack(spacing: theme.spacing.xs) {
                HarnessIcon(harness: harness)
                FadingTitle(text: title)
                Spacer(minLength: 0)
                if forkCount + childCount > 0 {
                    Button(action: toggleForks) {
                        Image(systemName: forksExpanded ? "chevron.down" : "chevron.right")
                            .font(.ui(size: theme.type.uiCaption, weight: .semibold))
                            .foregroundStyle(muted)
                            .frame(width: theme.controls.icon - theme.spacing.xs, height: theme.controls.icon - theme.spacing.xs)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // Its click area reaches past the line: centered over the dot below, and no taller than the title.
                    .padding(.vertical, -theme.spacing.xxs).padding(.trailing, -theme.spacing.xxs)
                    .help("\(forksExpanded ? "Hide" : "Show") \(SessionRow.membersLabel(forkCount, childCount))")
                    .accessibilityLabel("\(forksExpanded ? "Hide" : "Show") \(SessionRow.membersLabel(forkCount, childCount))")
                }
            }
            HStack(spacing: theme.spacing.s) {
                // Moves on when the label would change: each minute in the first hour, then hourly, then daily.
                TimelineView(RelativeTime.Schedule(date: lastActivity)) { context in
                    Text(lastActivity.map { RelativeTime.ago($0, now: context.date) } ?? " ")
                }
                .font(.ui(size: theme.type.uiCaption))
                .foregroundStyle(muted)
                .monospacedDigit()
                Spacer(minLength: 0)
                // The Session's pull requests (ADR 0177), like the desktop app: glyph, count, a card on hover.
                if !pullRequests.isEmpty { PullRequestBadge(items: pullRequests, onSelection: selected) }
                CacheRingDot(state: state, warmth: warmth, onSelection: selected)
            }
            .frame(height: CacheRingDot.size)  // the same with and without the ring
        }
    }
}

/// The Workspace switcher: the Picker over Workspaces.
struct WorkspaceSwitcher: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    var close: () -> Void
    var edit: (WorkspaceEditor.Mode) -> Void
    @State private var picker: PickerModel?

    var body: some View {
        Group {
            if let picker { PickerView(model: picker, onClose: close).frame(width: 380, height: 320) }
        }
        .onAppear {
            picker = PickerModel(placeholder: "Switch to Workspace", source: { model.workspacePickerEntries() },
                                 recency: { model.workspaceRecency }) { entry in
                close()
                if entry.id == "new" { edit(.create) } else if let id = Int64(entry.id) { model.switchWorkspace(id) }
            }
        }
        .contextMenu {
            if let ws = model.currentWorkspace { Button("Edit “\(ws.name)”…") { close(); edit(.edit(ws.id!)) } }
        }
        .safeAreaInset(edge: .bottom) {
            if let ws = model.currentWorkspace {
                HStack {
                    Button("Edit “\(ws.name)”…") { close(); edit(.edit(ws.id!)) }.buttonStyle(.link)
                    Spacer()
                }
                .padding(theme.spacing.s)
            }
        }
    }
}

/// Rename Session… (ADR 0187), from the row's menu or the Session menu. On the window, so it opens with the sidebar hidden.
struct SessionRenameAlert: ViewModifier {
    @Bindable var model: AppModel

    func body(content: Content) -> some View {
        let id = model.renamingSession
        let renamed = id.map { model.sidebar.names[$0.rawValue] != nil } ?? false
        content
            .alert("Rename Session", isPresented: Binding { model.renamingSession != nil } set: { if !$0 { model.renamingSession = nil } },
                   presenting: id) { id in
                TextField("Name", text: $model.renameText)
                Button("Rename") { model.renameSession(id, to: model.renameText) }.disabled(model.renameText.trimmingCharacters(in: .whitespaces).isEmpty)
                if renamed { Button("Use Original Name") { model.renameSession(id, to: nil) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("The name shows only in \(AppIdentity.name). The terminal and other apps keep the original one.") }
    }
}

/// Create or edit a Workspace: a name and its repo folders.
struct WorkspaceEditor: View {
    @Environment(\.theme) private var theme
    enum Mode: Identifiable, Hashable {
        case create, edit(Int64)
        var id: String { if case .edit(let i) = self { "edit-\(i)" } else { "create" } }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var mode: Mode
    @State private var name = ""
    @State private var repos: [String] = []
    @State private var suggestions: [(path: String, sessions: Int)] = []
    @State private var error: String?
    /// Nil: the harness's Default Account.
    @State private var accountIds: [Harness: Int64] = [:]
    /// The `folders` membership rule (ADR 0128): Sessions from other apps in these folders show up.
    @State private var showsOtherApps = false
    @State private var deleting = false

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.m) {
            Text(mode == .create ? "New Workspace" : "Edit Workspace").font(.ui(.headline))
            TextField("Name", text: $name, prompt: Text("Client X"))
            ForEach(model.harnesses.withAccounts(accountIds)) { harness in
                AccountPicker(harness: harness, accountId: $accountIds[harness])
            }
            Text("Repo folders").font(.ui(.subheadline))
            List {
                ForEach(repos, id: \.self) { repo in
                    HStack {
                        Text(repo).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { repos.removeAll { $0 == repo } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel("Remove \(repo)")
                    }
                }
                let open = suggestions.filter { !repos.contains($0.path) }
                if !open.isEmpty {
                    Section("Suggested from Unsorted") {
                        ForEach(open, id: \.path) { s in
                            Button { repos.append(s.path) } label: {
                                HStack {
                                    Image(systemName: "plus.circle")
                                    Text(s.path).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text("\(s.sessions)").foregroundStyle(.textSecondary)
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            .frame(minHeight: 180)
            VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                Toggle("Show Sessions from other apps", isOn: $showsOtherApps)
                Text("Sessions started in the terminal or the desktop app in these folders appear in their folder's Section. Remove one from the Workspace to hide it.")
                    .font(.ui(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Add Folder…", action: addFolder)
                if case .edit(let id) = mode {
                    Button("Delete Workspace…", role: .destructive) { deleting = true }
                        .confirmationDialog("Delete “\(savedName(id))”?", isPresented: $deleting) {
                            Button("Delete Workspace", role: .destructive) { delete(id) }
                        } message: { Text(deleteMessage(id)) }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(mode == .create ? "Create" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let error { Text(error).foregroundStyle(.red).font(.ui(.caption)) }
        }
        .padding()
        .frame(width: 520, height: 560)
        .onAppear(perform: load)
    }

    private func load() {
        suggestions = (try? model.store.suggestedRepos()) ?? []
        if case .edit(let id) = mode {
            let ws = model.sidebar.workspaces.first { $0.id == id }
            name = ws?.name ?? ""
            accountIds = model.sidebar.workspaceAccounts[id] ?? [:]
            showsOtherApps = ws?.membershipRule == .folders
            repos = (try? model.store.repos(of: id)) ?? []
        }
    }

    /// One for each harness: a default one takes the choice back.
    private var accounts: [Int64] { Harness.allCases.compactMap { model.account(AccountKey($0, account: accountIds[$0])).id } }

    private var membership: MembershipRule { showsOtherApps ? .folders : .chosen }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        // Not modal (see FolderPicker): a modal panel from inside a SwiftUI action could leave the app spinning.
        panel.begin { response in
            guard response == .OK else { return }
            MainActor.assumeIsolated {
                for url in panel.urls where !repos.contains(url.path) { repos.append(url.path) }
            }
        }
    }

    /// The Workspace's name as saved, not as being typed.
    private func savedName(_ id: Int64) -> String { model.sidebar.workspaces.first { $0.id == id }?.name ?? name }

    private func deleteMessage(_ id: Int64) -> String {
        let count = model.sidebar.sessionCounts[id] ?? 0
        guard count > 0 else { return "Its Sections are deleted. It has no Sessions." }
        return "Its Sections are deleted, and its \(count == 1 ? "Session leaves" : "\(count) Sessions leave") it. No Session is deleted from disk; Import Session… brings them into another Workspace."
    }

    private func delete(_ id: Int64) {
        do {
            try model.deleteWorkspace(id)
            dismiss()
        } catch {
            self.error = "Couldn't delete the Workspace: \(error.localizedDescription)"
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        do {
            switch mode {
            case .create: try model.createWorkspace(name: trimmed, repos: repos, accounts: accounts, membership: membership)
            case .edit(let id): try model.updateWorkspace(id, name: trimmed, repos: repos, accounts: accounts, membership: membership)
            }
            dismiss()
        } catch {
            self.error = String(describing: error)
        }
    }
}

/// The Debug panel (component `debugPanel`, ⌥⌘I): the debug view in a panel beside the Session.
struct DebugPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        SidePanel(title: "Debug") {
            VStack(spacing: 0) {
                PanelBar(leading: theme.spacing.ml, trailing: theme.spacing.s) {
                    Text("Debug").font(.ui(size: theme.type.ui, weight: .semibold))
                    Spacer(minLength: theme.spacing.s)
                    Button { model.showDebug = false } label: { Label("Close Debug", systemImage: "xmark") }
                        .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
                        .help("Close the Debug panel (⌥⌘I)")
                    SidePaneToggle.Room()
                }
                DebugPanelView().frame(maxHeight: .infinity)
            }
        }
    }
}

/// The debug view (roadmap step 21): app footprint, process groups (age, footprint), the Ledger, the last
/// audit, unsupported JSONL rows of the open Session, and Layout and index errors. Refreshes every 2 s while
/// it's open, and nothing runs while it's closed.
struct DebugPanelView: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    @State private var snapshot = DebugSnapshot()
    @State private var unsupported: [UnsupportedEntryRecord] = []
    @State private var raw: [Int64: String] = [:]
    @State private var showUnsupportedRows = false
    @AppStorage(TranscriptModel.splitErrorsKey) private var splitFailingSteps = false

    var body: some View {
        Form {
            Section("App") {
                LabeledContent("Footprint", value: snapshot.appFootprint.map(Self.mb) ?? "—")
                LabeledContent("Layout", value: model.layouts.source == .bundled ? "bundled default" : "user file")
                if let error = model.layouts.lastError {
                    Text(error.description).foregroundStyle(.red).font(.ui(.caption))
                }
                if let error = model.lastIndexError { Text("Index: \(error)").foregroundStyle(.red).font(.ui(.caption)) }
                LabeledContent("claude", value: snapshot.executable ?? "not found")
                LabeledContent("Environment", value: snapshot.environment ?? "—")
            }
            Section("Transcript") {
                Toggle("Split out failing steps", isOn: $splitFailingSteps)
                    .onChange(of: splitFailingSteps) { _, on in Task { await model.transcript?.setSplitErrors(on) } }
                Text("Each failing step gets its own red, expanded group, instead of staying in its group like the desktop app.")
                    .font(.ui(.caption)).foregroundStyle(.textSecondary)
            }
            Section("Process groups (\(snapshot.groups.count))") {
                if snapshot.groups.isEmpty { Text("None running").foregroundStyle(.textSecondary) }
                ForEach(snapshot.groups) { g in
                    VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                        Text(g.entry.session.rawValue.prefix(8) + "… · pgid \(g.pgid)").font(.uiMono(.callout))
                        Text("\(g.members.count) process\(g.members.count == 1 ? "" : "es") · \(Self.mb(g.footprint)) · \(Self.age(g.age))")
                            .font(.ui(.caption)).foregroundStyle(.textSecondary)
                    }
                }
            }
            Section("Ledger (\(snapshot.ledger.count))") {
                ForEach(snapshot.ledger, id: \.pid) { e in
                    Text("pid \(e.pid) · pgid \(e.pgid) · \(e.session.rawValue.prefix(8))… · started \(e.startTime.formatted(date: .omitted, time: .standard))")
                        .font(.uiMono(.caption))
                }
                HStack {
                    Text(snapshot.lastAudit ?? "No audit yet").font(.ui(.caption)).foregroundStyle(.textSecondary)
                    Spacer()
                    Button("Audit Now") { Task { _ = await model.services.auditNow(); await refresh() } }
                        .disabled(!model.ownsProcesses)
                        .help(model.ownsProcesses ? "Kill processes that carry the Marker but have no live Runner" : "Another copy of the app owns the processes")
                }
            }
            if let id = model.selectedSessionID {
                Section("Unsupported rows (\(unsupported.count))") {
                    Toggle("Show them in the transcript", isOn: $showUnsupportedRows)
                        .onChange(of: showUnsupportedRows) { _, on in Task { await model.transcript?.setShowUnsupported(on) } }
                    ForEach(unsupported, id: \.offset) { u in
                        VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                            Text("\(u.type ?? "no type") @ \(u.offset)").font(.uiMono(.caption))
                            if let text = raw[u.offset] {
                                Text(text).font(.uiMono(.caption2)).foregroundStyle(.textSecondary).lineLimit(6).textSelection(.enabled)
                            } else {
                                Button("Show raw JSON") { raw[u.offset] = rawLine(id, u.offset) }.buttonStyle(.link).font(.ui(.caption))
                            }
                        }
                    }
                }
                .task(id: id) { unsupported = (try? model.store.unsupportedEntries(id)) ?? []; raw = [:] }
            }
        }
        .formStyle(.grouped)
        .task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func refresh() async {
        snapshot = await DebugSnapshot.collect(model)
    }

    private func rawLine(_ id: SessionID, _ offset: Int64) -> String {
        guard let path = try? model.store.session(id)?.path,
              let data = try? TranscriptFileReader(fileURL: URL(fileURLWithPath: path)).rawLine(at: UInt64(offset)) else { return "(unreadable)" }
        return String(decoding: data.prefix(4000), as: UTF8.self)
    }

    static func mb(_ bytes: UInt64) -> String { String(format: "%.1f MB", Double(bytes) / 1_048_576) }
    static func age(_ t: TimeInterval) -> String {
        t < 60 ? "\(Int(t)) s" : t < 3600 ? "\(Int(t / 60)) min" : String(format: "%.1f h", t / 3600)
    }
}

struct DebugSnapshot {
    var appFootprint: UInt64?
    var groups: [ProcessGroupSummary] = []
    var ledger: [LedgerEntry] = []
    var lastAudit: String?
    var executable: String?
    var environment: String?

    @MainActor static func collect(_ model: AppModel) async -> DebugSnapshot {
        let services = model.services
        var s = DebugSnapshot()
        s.appFootprint = MemoryFootprint.current()
        s.ledger = (try? await services.ledger.entries()) ?? []
        let ledger = s.ledger
        s.groups = await Task.detached(priority: .utility) { ProcessGroupSummary.summarize(ledger) }.value
        s.lastAudit = services.lastAudit.map { a in services.lastAuditAt.map { "\(a) · \($0.formatted(date: .omitted, time: .shortened))" } ?? a }
        s.executable = services.executable?.path
        s.environment = services.environment.note
        return s
    }
}

/// A Section's header: its name, a drop target for dragged Sessions, and a menu to add, rename or delete
/// Sections (M2 step 29).
struct SectionHeader: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    let section: SectionRecord
    /// Under an open Section's rows, not right under another header.
    var followsRows = false
    @State private var renaming = false
    @State private var creating = false
    @State private var deleting = false
    @State private var name = ""
    @State private var hovering = false

    private var sessionCount: Int {
        model.sidebar.sections.first { $0.id == section.id }?.sessions.count ?? 0
    }

    private func toggle() {
        model.noteSidebarToggle()
        model.setSectionExpanded(section.id ?? -1, model.sectionsCollapsed.contains(section.id ?? -1))
    }

    private var plusHelp: String {
        guard let folder = section.defaultFolder ?? section.repoPath else { return "New Session in “\(section.name)”" }
        return "New Session in “\(section.name)”, in \(URL(fileURLWithPath: folder).lastPathComponent)"
    }

    var body: some View {
        let expanded = model.showsRows(of: section.id ?? -1)
        let hovering = hovering && !model.sectionReorder.isActive
        HStack(spacing: 0) {
            // A click anywhere but on the + collapses the Section, like the desktop app's folder headers (ADR 0108).
            SectionName(name: section.name, expanded: expanded)
            // Secondary, medium: a header has to be found at a glance among bright rows (ADR 0168).
            .foregroundStyle(theme.textColor(hovering ? .primary : .secondary))
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .accessibilityElement(children: .ignore)
            .accessibilityAction(.default, toggle)
            .accessibilityAction(named: "Move Up") { model.stepSection(section.id ?? -1, by: -1) }
            .accessibilityAction(named: "Move Down") { model.stepSection(section.id ?? -1, by: 1) }
            .help(expanded ? "Collapse “\(section.name)”" : "Expand “\(section.name)”")
            .accessibilityLabel(section.name)
            .accessibilityAddTraits([.isHeader, .isButton])
            .accessibilityValue(expanded ? "expanded" : "collapsed")
            // Shown on hover, like the design's quiet folder headers; VoiceOver always reaches it.
            Button { model.newSession(inSection: section) } label: {
                Image(systemName: "plus").font(.ui(size: theme.type.uiCaption, weight: .semibold))
            }
            .buttonStyle(BarButtonStyle())
            .opacity(hovering ? 1 : 0)
            .help(plusHelp)
            .accessibilityLabel("New Session in \(section.name)")
            .padding(.trailing, theme.spacing.xs)
        }
        // The rows' hover wash, exactly as wide as theirs.
        .background(RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
            .fill(theme.textColor(.primary).opacity(hovering ? Wash.hover : 0)))
        .contentShape(Rectangle())
        .onHover { self.hovering = $0 }
        // The press that drags the Section is found by this view's frame; its place stays empty while it's lifted.
        .background(ViewAnchor { model.sectionReorder.register(section.id ?? -1, $0) })
        .opacity(model.sectionReorder.lifted == section.id ? 0 : 1)
        .padding(.horizontal, -theme.spacing.s)
        // The gaps around the 32 pt: 15 pt under rows, 4 pt under another header (like the desktop app), 2 pt above the
        // first row. The List adds 4 pt above and below a row, and a row's fill starts 1 pt inside it.
        .padding(.top, followsRows ? theme.spacing.s + theme.spacing.xxs : -1)
        .padding(.bottom, -3)  // raw: 1 pt left of the List's 4
        .contextMenu {
            Button("New Section…") { name = ""; creating = true }
            Button("Rename “\(section.name)”…") { name = section.name; renaming = true }
            Divider()
            Button("Delete “\(section.name)”…", role: .destructive) { deleting = true }
        }
        .confirmationDialog("Delete “\(section.name)”?", isPresented: $deleting) {
            Button("Delete Section", role: .destructive) { model.deleteSection(section.id!) }
        } message: {
            Text(sessionCount == 0 ? "The Section is empty."
                 : "Its \(sessionCount == 1 ? "Session leaves" : "\(sessionCount) Sessions leave") this Workspace. Nothing is deleted from disk; Import Session… brings them back.")
        }
        .alert("New Section", isPresented: $creating) {
            TextField("Name", text: $name)
            Button("Create") { model.createSection(named: name) }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: { Text("Drag Sessions into it. They stay there until you move them or delete the Section.") }
        .alert("Rename Section", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Rename") { model.renameSection(section.id!, to: name) }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// A one-line title that fades out at its end instead of an ellipsis when it doesn't fit (like the desktop
/// app), and takes only its own width when it does, so what follows sits right after it.
struct FadingTitle: View {
    @Environment(\.theme) private var theme
    let text: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(text).lineLimit(1).fixedSize()
            Text(text).lineLimit(1).fixedSize()
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
                .mask {
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: theme.spacing.xl)
                    }
                }
        }
        .accessibilityLabel(text)
    }
}
