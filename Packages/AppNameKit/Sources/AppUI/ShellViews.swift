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
        List(selection: Binding(get: { model.selectedSessionID }, set: { model.select($0) })) {
            ForEach(model.sidebar.sections) { section in
                Section {
                    // Rows are identified by `sessionID`, the selection's type: List ignores a `.tag` whose
                    // type differs from the ForEach identity, and clicks then select nothing (macOS 27.2).
                    ForEach(model.ordered(section.sessions), id: \.sessionID) { session in
                        SessionEntry(session: session) { row in
                            row.draggable(session.id)
                                .dropDestination(for: String.self) { ids, _ in model.drop(ids, onto: section.id) }
                        }
                    }
                    if section.sessions.isEmpty {
                        Text(section.record.kind == .custom ? "Drag Sessions here" : "No Sessions yet")
                            .font(.caption).foregroundStyle(.tertiary)
                            .dropDestination(for: String.self) { ids, _ in model.drop(ids, onto: section.id) }
                    }
                } header: {
                    SectionHeader(section: section.record)
                        .dropDestination(for: String.self) { ids, _ in model.drop(ids, onto: section.id) }
                }
            }
            if model.sidebar.workspaces.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Group your repos into a Workspace to sort Sessions automatically.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("New Workspace…") { model.workspaceEditor = .create }
                    }
                    .padding(.vertical, 4)
                }
            }
            Section(isExpanded: $model.unsortedExpanded) {
                ForEach(model.ordered(model.unsorted), id: \.sessionID) { SessionEntry(session: $0) }
                if model.sidebar.unsortedCount > model.unsorted.count, model.unsortedExpanded {
                    Text("Showing the \(model.unsorted.count) most recent").font(.caption).foregroundStyle(.tertiary)
                }
            } header: {
                Label("Unsorted (\(model.sidebar.unsortedCount))", systemImage: "tray")
            }
            if model.sidebar.orphanRunCount > 0 {
                Section(isExpanded: $model.temporaryExpanded) {
                    ForEach(model.orphanRuns, id: \.sessionID) { SessionRow(session: $0, isRun: true) }
                } header: {
                    Label("Temporary (\(model.sidebar.orphanRunCount))", systemImage: "clock.arrow.circlepath")
                        .help("Automated runs in temp folders whose parent Session isn't known")
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(theme.surface == .ink ? .hidden : .automatic)
        .overlay {
            if model.indexing && model.sidebar.unsortedCount == 0 && model.sidebar.sections.isEmpty {
                ProgressView("Indexing…")
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    let repos = model.currentWorkspaceID.flatMap { try? model.store.repos(of: $0) } ?? []
                    ForEach(repos, id: \.self) { repo in
                        Button(URL(fileURLWithPath: repo).lastPathComponent) { model.newSession(in: URL(fileURLWithPath: repo)) }
                    }
                    if !repos.isEmpty { Divider() }
                    Button("Choose Folder…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        if panel.runModal() == .OK, let url = panel.url { model.newSession(in: url) }
                    }
                } label: {
                    Label("New Session", systemImage: "square.and.pencil")
                }
                .help("New Session")
            }
        }
        .sheet(item: $model.workspaceEditor) { mode in WorkspaceEditor(mode: mode) }
    }
}

/// A sidebar Session plus, when it started automated runs, a disclosure listing them (ADR 0036).
/// `decorate` adds modifiers to the Session's own row (drag and drop), not to its runs.
struct SessionEntry<Decorated: View>: View {
    @Environment(AppModel.self) private var model
    var session: SessionSummary
    var decorate: (SessionRow) -> Decorated

    init(session: SessionSummary, decorate: @escaping (SessionRow) -> Decorated) {
        self.session = session
        self.decorate = decorate
    }

    var body: some View {
        if session.runCount > 0 {
            DisclosureGroup(isExpanded: Binding(get: { model.runsExpanded.contains(session.sessionID) },
                                                set: { model.setRunsExpanded(session.sessionID, $0) })) {
                ForEach(model.runs[session.sessionID] ?? [], id: \.sessionID) { SessionRow(session: $0, isRun: true) }
                if session.runCount > (model.runs[session.sessionID]?.count ?? 0), model.runsExpanded.contains(session.sessionID) {
                    Text("Showing the \(model.runs[session.sessionID]?.count ?? 0) most recent").font(.caption).foregroundStyle(.tertiary)
                }
            } label: {
                decorate(SessionRow(session: session))
            }
        } else {
            decorate(SessionRow(session: session))
        }
    }
}

extension SessionEntry where Decorated == SessionRow {
    init(session: SessionSummary) { self.init(session: session) { $0 } }
}

struct SessionRow: View {
    @Environment(AppModel.self) private var model
    var session: SessionSummary
    /// An automated run listed under its parent (ADR 0036): it can't be moved into a Section.
    var isRun = false

    var body: some View {
        let state = model.attention(of: session.sessionID)
        // One line: dot, title, time since last activity. The Section already names the repo.
        HStack(spacing: 6) {
            CacheRingDot(state: state, warmth: CacheWarmth.from(
                ttl: session.cacheTTL, lastResponse: session.lastResponseAt,
                usage: session.lastUsageJSON.flatMap { try? JSONDecoder().decode(Usage.self, from: Data($0.utf8)) }))
            Text(session.displayName).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if session.runCount > 0 {
                Label("\(session.runCount)", systemImage: "square.stack")
                    .labelStyle(.titleAndIcon).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .help("\(session.runCount) automated runs this Session started")
            }
            if let last = session.lastActivityAt {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Text(RelativeTime.short(last, now: context.date))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                .help(last.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(session.displayName), \(state.label)\(session.runCount > 0 ? ", \(session.runCount) automated runs" : "")")
        .tag(Optional(session.sessionID))
        .contextMenu {
            if !isRun {
                Menu("Move to") {
                    ForEach(model.sidebar.sections) { section in
                        Button(section.record.name) { model.moveSession(session.sessionID, toSection: section.id) }
                    }
                }
                Button("Sort Automatically") { model.resetAssignment(session.sessionID) }
                Divider()
            }
            Button("Re-sort by Recent Activity") { model.resort() }
        }
    }
}

/// The Workspace switcher: the Picker over Workspaces.
struct WorkspaceSwitcher: View {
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
                .padding(8)
            }
        }
    }
}

/// Create or edit a Workspace: a name and its repo folders.
struct WorkspaceEditor: View {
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
        VStack(alignment: .leading, spacing: 12) {
            Text(mode == .create ? "New Workspace" : "Edit Workspace").font(.headline)
            TextField("Name", text: $name, prompt: Text("Client X"))
            Text("Repo folders").font(.subheadline)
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
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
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
        if panel.runModal() == .OK {
            for url in panel.urls where !repos.contains(url.path) { repos.append(url.path) }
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
    @Environment(AppModel.self) private var model
    @State private var snapshot = DebugSnapshot()
    @State private var unsupported: [UnsupportedEntryRecord] = []
    @State private var raw: [Int64: String] = [:]
    @State private var showUnsupportedRows = false

    var body: some View {
        Form {
            Section("App") {
                LabeledContent("Footprint", value: snapshot.appFootprint.map(Self.mb) ?? "—")
                LabeledContent("Layout", value: model.layouts.source == .bundled ? "bundled default" : "user file")
                if let error = model.layouts.lastError {
                    Text(error.description).foregroundStyle(.red).font(.caption)
                }
                if let error = model.lastIndexError { Text("Index: \(error)").foregroundStyle(.red).font(.caption) }
                if let hooks = model.hooksUnavailable { Text(hooks).foregroundStyle(.orange).font(.caption) }
                LabeledContent("claude", value: snapshot.executable ?? "not found")
            }
            Section("Process groups (\(snapshot.groups.count))") {
                if snapshot.groups.isEmpty { Text("None running").foregroundStyle(.secondary) }
                ForEach(snapshot.groups) { g in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(g.entry.session.rawValue.prefix(8) + "… · pgid \(g.pgid)").font(.system(.callout, design: .monospaced))
                        Text("\(g.members.count) process\(g.members.count == 1 ? "" : "es") · \(Self.mb(g.footprint)) · \(Self.age(g.age))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Ledger (\(snapshot.ledger.count))") {
                ForEach(snapshot.ledger, id: \.pid) { e in
                    Text("pid \(e.pid) · pgid \(e.pgid) · \(e.session.rawValue.prefix(8))… · started \(e.startTime.formatted(date: .omitted, time: .standard))")
                        .font(.system(.caption, design: .monospaced))
                }
                HStack {
                    Text(snapshot.lastAudit ?? "No audit yet").font(.caption).foregroundStyle(.secondary)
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
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(u.type ?? "no type") @ \(u.offset)").font(.system(.caption, design: .monospaced))
                            if let text = raw[u.offset] {
                                Text(text).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary).lineLimit(6).textSelection(.enabled)
                            } else {
                                Button("Show raw JSON") { raw[u.offset] = rawLine(id, u.offset) }.buttonStyle(.link).font(.caption)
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
    @Environment(AppModel.self) private var model
    let section: SectionRecord
    @State private var renaming = false
    @State private var creating = false
    @State private var name = ""

    var body: some View {
        HStack(spacing: 4) {
            if section.kind == .custom { Image(systemName: "folder.badge.person.crop").foregroundStyle(.tertiary) }
            Text(section.name)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("New Section…") { name = ""; creating = true }
            Button("Rename “\(section.name)”…") { name = section.name; renaming = true }
            if section.kind == .custom {
                Divider()
                Button("Delete “\(section.name)”", role: .destructive) { model.deleteSection(section.id!) }
                    .help("Its Sessions go back to automatic sorting")
            }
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
