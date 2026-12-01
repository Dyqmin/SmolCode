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

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
        SidebarHeader()
        if !model.sidebar.workspaces.isEmpty {
            WorkspaceCard().padding(.horizontal, theme.spacing.s).padding(.bottom, theme.spacing.xs)
        }
        // Selection is drawn by the rows in the app's accent (ADR 0065): the List's own highlight always uses the
        // system accent and ignores `.tint`. Clicks select; the arrow keys move through the visible rows.
        List {
            ForEach(model.sidebar.sections) { section in
                Section {
                    // Rows are identified by `sessionID`, the selection's type: List ignores a `.tag` whose
                    // type differs from the ForEach identity, and clicks then select nothing (macOS 27.2).
                    ForEach(ForkFamilies.group(model.ordered(section.sessions)), id: \.session.sessionID) { family in
                        FamilyRows(family: family, sectionID: section.id)
                    }
                    if section.sessions.isEmpty {
                        Text(section.record.kind == .custom ? "Drag Sessions here" : "No Sessions yet")
                            .font(.ui(.caption)).foregroundStyle(theme.textColor(.tertiary))
                            .dropDestination(for: String.self) { ids, _ in model.drop(ids, onto: section.id) }
                    }
                } header: {
                    SectionHeader(section: section.record)
                        .dropDestination(for: String.self) { ids, _ in model.drop(ids, onto: section.id) }
                }
            }
            if model.sidebar.workspaces.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: theme.spacing.s) {
                        Text("Group your repos into a Workspace to sort Sessions automatically.")
                            .font(.ui(.callout)).foregroundStyle(theme.textColor(.secondary))
                            .fixedSize(horizontal: false, vertical: true)
                        Button("New Workspace…") { model.workspaceEditor = .create }
                    }
                    .padding(.vertical, theme.spacing.xs)
                }
            }
        }
        .listStyle(.sidebar)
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
        // A fresh list per Workspace: reusing the outline's rows across a switch left headers and rows at
        // stale positions and indents.
        .id(model.currentWorkspaceID)
        .scrollContentBackground(theme.surface == .ink ? .hidden : .automatic)
        .overlay {
            if model.indexing && model.sidebar.unsortedCount == 0 && model.sidebar.sections.isEmpty {
                ProgressView("Indexing…")
            }
        }
        }
        // Ink: the sidebar is its own shade, a step above the window (ADR 0065).
        .background { if theme.surface == .ink { theme.palette.color(\.sidebar).ignoresSafeArea() } }
        .sheet(item: $model.workspaceEditor) { mode in WorkspaceEditor(mode: mode).themedPresentation(theme) }
    }
}

/// Under the selected Session, when it has side chats: one quiet row that shows the side chat panel (ADR 0096).
struct SideChatRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let parent: SessionID

    var body: some View {
        let chats = model.selectedSessionID == parent ? model.selectedSideChats : []
        if !chats.isEmpty {
            let open = model.sideChatPanelOpen
            HStack(spacing: theme.spacing.s) {
                Image(systemName: SideChatSymbol.name).font(.ui(size: theme.type.uiSmall))
                Text(chats.count == 1 ? "Side chat" : "Side chats · \(chats.count)").lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.ui(size: theme.type.uiSmall + 0.5))  // raw: a step below Session rows
            .foregroundStyle(open ? theme.textColor(.primary) : theme.textColor(.secondary))
            .padding(.leading, theme.spacing.l).padding(.vertical, theme.spacing.xxs)
            .contentShape(Rectangle())
            .onTapGesture { model.toggleSideChatPanel() }
            .listRowBackground(open ? RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
                .fill(Color.primary.opacity(0.08)).padding(.horizontal, theme.spacing.s) : nil)
            .help(open ? "Hide the side chat panel (⌘;)" : "Show the side chat panel (⌘;)")
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.toggleSideChatPanel() }
        }
    }
}

/// A Session and, when it has forks, a disclosure listing them under it (ADR 0039). Expanded by default,
/// like the desktop app; a collapsed family opens when one of its forks is selected.
struct FamilyRows: View {
    @Environment(AppModel.self) private var model
    var family: SessionFamily
    /// The Section the rows sit in, for drag and drop (nil in Unsorted).
    var sectionID: Int64?

    var body: some View {
        if family.forks.isEmpty {
            row(family.session, forkCount: 0)
        } else {
            DisclosureGroup(isExpanded: Binding(
                get: { model.forksExpanded(family) },
                set: { model.setForksExpanded(family.session.sessionID, $0) })) {
                ForEach(family.forks, id: \.sessionID) { row($0, forkCount: 0, isFork: true) }
            } label: {
                row(family.session, forkCount: family.forks.count)
            }
        }
        SideChatRow(parent: family.session.sessionID)
    }

    @ViewBuilder private func row(_ s: SessionSummary, forkCount: Int, isFork: Bool = false) -> some View {
        let r = SessionRow(session: s, forkCount: forkCount, isFork: isFork)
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
        !forksCollapsed.contains(family.session.sessionID) || family.forks.contains { $0.sessionID == selectedSessionID }
    }

    /// The Sessions the sidebar shows, top to bottom (for the arrow keys).
    var visibleSidebarSessionIDs: [SessionID] {
        sidebar.sections.flatMap { section in
            ForkFamilies.group(ordered(section.sessions)).flatMap { family in
                [family.session.sessionID] + (forksExpanded(family) ? family.forks.map(\.sessionID) : [])
            }
        }
    }
}

struct SessionRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    var session: SessionSummary
    /// Forks listed under this Session (shown as a count), and whether this row is itself a fork.
    var forkCount = 0
    var isFork = false

    var body: some View {
        let state = model.attention(of: session.sessionID)
        let selected = model.selectedSessionID == session.sessionID
        // One line: dot and title (ADR 0090). The Section already names the repo; the row's tooltip has the time.
        HStack(spacing: theme.spacing.s) {
            CacheRingDot(state: state, warmth: CacheWarmth.from(
                ttl: session.cacheTTL, lastResponse: session.lastResponseAt,
                usage: session.lastUsageJSON.flatMap { try? JSONDecoder().decode(Usage.self, from: Data($0.utf8)) }))
            Text(session.displayName).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if forkCount > 0 || isFork {
                HStack(spacing: theme.spacing.xxs) {
                    Image(systemName: "arrow.triangle.branch")
                    if forkCount > 0 { Text("\(forkCount)").monospacedDigit() }
                }
                .font(.ui(.caption)).foregroundStyle(selected ? theme.palette.color(\.onSelection).opacity(0.7) : theme.textColor(.secondary))
                .help(isFork ? "A fork" : "\(forkCount) fork\(forkCount == 1 ? "" : "s")")
            }
        }
        .font(.ui(size: theme.type.ui + 0.5, weight: selected ? .medium : .regular))  // raw: rows a half step above chrome text
        .foregroundStyle(selected ? theme.palette.color(\.onSelection) : theme.textColor(.primary))
        .padding(.vertical, theme.spacing.xs + theme.spacing.xxs)
        .contentShape(Rectangle())
        .onTapGesture { model.select(session.sessionID) }
        .help(session.lastActivityAt.map { "\(state.label) · last active \($0.formatted(date: .abbreviated, time: .shortened))" } ?? state.label)
        // The selected row is filled with `palette.selection` (ADRs 0090, 0097); the List's own highlight ignores `.tint`.
        .listRowBackground(selected ? RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
            .fill(theme.palette.color(\.selection)).padding(.horizontal, theme.spacing.s) : nil)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(session.displayName), \(state.label)\(isFork ? ", fork" : forkCount > 0 ? ", \(forkCount) forks" : "")")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.select(session.sessionID) }
        .contextMenu {
            Button("Fork Session", systemImage: "arrow.triangle.branch") { model.forkSession(session.sessionID) }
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

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.m) {
            Text(mode == .create ? "New Workspace" : "Edit Workspace").font(.ui(.headline))
            TextField("Name", text: $name, prompt: Text("Client X"))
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
                                    Text("\(s.sessions)").foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            .frame(minHeight: 180)
            HStack {
                Button("Add Folder…", action: addFolder)
                if case .edit(let id) = mode {
                    Button("Delete Workspace", role: .destructive) {
                        try? model.deleteWorkspace(id)
                        dismiss()
                    }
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
        .frame(width: 520, height: 420)
        .onAppear(perform: load)
    }

    private func load() {
        suggestions = (try? model.store.suggestedRepos()) ?? []
        if case .edit(let id) = mode {
            name = model.sidebar.workspaces.first { $0.id == id }?.name ?? ""
            repos = (try? model.store.repos(of: id)) ?? []
        }
    }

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

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        do {
            switch mode {
            case .create: try model.createWorkspace(name: trimmed, repos: repos)
            case .edit(let id): try model.updateWorkspace(id, name: trimmed, repos: repos)
            }
            dismiss()
        } catch {
            self.error = String(describing: error)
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
                if let hooks = model.hooksUnavailable { Text(hooks).foregroundStyle(.orange).font(.ui(.caption)) }
                LabeledContent("claude", value: snapshot.executable ?? "not found")
            }
            Section("Transcript") {
                Toggle("Split out failing steps", isOn: $splitFailingSteps)
                    .onChange(of: splitFailingSteps) { _, on in Task { await model.transcript?.setSplitErrors(on) } }
                Text("Each failing step gets its own red, expanded group, instead of staying in its group like the desktop app.")
                    .font(.ui(.caption)).foregroundStyle(.secondary)
            }
            Section("Process groups (\(snapshot.groups.count))") {
                if snapshot.groups.isEmpty { Text("None running").foregroundStyle(.secondary) }
                ForEach(snapshot.groups) { g in
                    VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                        Text(g.entry.session.rawValue.prefix(8) + "… · pgid \(g.pgid)").font(.uiMono(.callout))
                        Text("\(g.members.count) process\(g.members.count == 1 ? "" : "es") · \(Self.mb(g.footprint)) · \(Self.age(g.age))")
                            .font(.ui(.caption)).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Ledger (\(snapshot.ledger.count))") {
                ForEach(snapshot.ledger, id: \.pid) { e in
                    Text("pid \(e.pid) · pgid \(e.pgid) · \(e.session.rawValue.prefix(8))… · started \(e.startTime.formatted(date: .omitted, time: .standard))")
                        .font(.uiMono(.caption))
                }
                HStack {
                    Text(snapshot.lastAudit ?? "No audit yet").font(.ui(.caption)).foregroundStyle(.secondary)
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
                                Text(text).font(.uiMono(.caption2)).foregroundStyle(.secondary).lineLimit(6).textSelection(.enabled)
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

    @MainActor static func collect(_ model: AppModel) async -> DebugSnapshot {
        let services = model.services
        var s = DebugSnapshot()
        s.appFootprint = MemoryFootprint.current()
        s.ledger = (try? await services.ledger.entries()) ?? []
        let ledger = s.ledger
        s.groups = await Task.detached(priority: .utility) { ProcessGroupSummary.summarize(ledger) }.value
        s.lastAudit = services.lastAudit.map { a in services.lastAuditAt.map { "\(a) · \($0.formatted(date: .omitted, time: .shortened))" } ?? a }
        s.executable = services.executable?.path
        return s
    }
}

/// A Section's header: its name, a drop target for dragged Sessions, and a menu to add, rename or delete
/// Sections (M2 step 29).
struct SectionHeader: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    let section: SectionRecord
    @State private var renaming = false
    @State private var creating = false
    @State private var deleting = false
    @State private var name = ""
    @State private var hovering = false

    private var sessionCount: Int {
        model.sidebar.sections.first { $0.id == section.id }?.sessions.count ?? 0
    }

    private var plusHelp: String {
        guard let folder = section.defaultFolder ?? section.repoPath else { return "New Session in “\(section.name)”" }
        return "New Session in “\(section.name)”, in \(URL(fileURLWithPath: folder).lastPathComponent)"
    }

    var body: some View {
        HStack(spacing: theme.spacing.xs) {
            Text(section.name).font(.ui(size: theme.type.uiSmall)).foregroundStyle(theme.textColor(.tertiary)).lineLimit(1)
            Spacer(minLength: 4)
            // Shown on hover, like the design's quiet folder headers; VoiceOver always reaches it.
            Button { model.newSession(inSection: section) } label: {
                Image(systemName: "plus").font(.ui(size: theme.type.uiCaption, weight: .semibold))
            }
            .buttonStyle(BarButtonStyle())
            .opacity(hovering ? 1 : 0)
            .help(plusHelp)
            .accessibilityLabel("New Session in \(section.name)")
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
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
