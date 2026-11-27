import AppCore
import Layouts
import SessionIndex
import SwiftUI

/// The sidebar: Workspace › Section › Session, plus the Unsorted inbox (workspaces.md).
struct SessionListView: View {
    @Environment(AppModel.self) private var model
    @State private var showingSwitcher = false
    @State private var editor: WorkspaceEditor.Mode?

    var body: some View {
        @Bindable var model = model
        List(selection: Binding(get: { model.selectedSessionID }, set: { model.select($0) })) {
            ForEach(model.sidebar.sections) { section in
                Section(section.record.name) {
                    ForEach(model.ordered(section.sessions)) { SessionRow(session: $0) }
                    if section.sessions.isEmpty {
                        Text("No Sessions yet").font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
            if model.sidebar.workspaces.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Group your repos into a Workspace to sort Sessions automatically.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("New Workspace…") { editor = .create }
                    }
                    .padding(.vertical, 4)
                }
            }
            Section(isExpanded: $model.unsortedExpanded) {
                ForEach(model.ordered(model.unsorted)) { SessionRow(session: $0) }
                if model.sidebar.unsortedCount > model.unsorted.count, model.unsortedExpanded {
                    Text("Showing the \(model.unsorted.count) most recent").font(.caption).foregroundStyle(.tertiary)
                }
            } header: {
                Label("Unsorted (\(model.sidebar.unsortedCount))", systemImage: "tray")
            }
        }
        .listStyle(.sidebar)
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
                .keyboardShortcut("n", modifiers: .command)
                .help("New Session (⌘N)")
            }
            ToolbarItem(placement: .navigation) {
                Button {
                    showingSwitcher = true
                } label: {
                    HStack(spacing: 4) {
                        Label(model.currentWorkspace?.name ?? "Workspaces", systemImage: "square.stack.3d.up")
                            .labelStyle(.titleAndIcon)
                        let elsewhere = model.needsYouElsewhere
                        if elsewhere > 0 {
                            Text("\(elsewhere)").font(.caption2.bold()).padding(.horizontal, 5)
                                .background(ThemeColor.needsYou.color, in: Capsule()).foregroundStyle(.white)
                                .accessibilityLabel("\(elsewhere) need you in other Workspaces")
                        }
                    }
                }
                .help("Switch Workspace (⇧⌘O)")
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .popover(isPresented: $showingSwitcher, arrowEdge: .bottom) {
                    WorkspaceSwitcher(close: { showingSwitcher = false }, edit: { editor = $0 })
                }
            }
        }
        .sheet(item: $editor) { mode in WorkspaceEditor(mode: mode) }
    }
}

struct SessionRow: View {
    @Environment(AppModel.self) private var model
    var session: SessionSummary

    var body: some View {
        let state = model.attention(of: session.sessionID)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          AttentionDot(state: state)
          VStack(alignment: .leading, spacing: 2) {
            Text(session.displayName).lineLimit(1)
            if let cwd = session.cwd {
                Text(URL(fileURLWithPath: cwd).lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
          }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(session.displayName), \(state.label)")
        .tag(Optional(session.sessionID))
        .contextMenu {
            Menu("Move to") {
                ForEach(model.sidebar.sections) { section in
                    Button(section.record.name) { model.moveSession(session.sessionID, toSection: section.id) }
                }
            }
            Button("Sort Automatically") { model.resetAssignment(session.sessionID) }
            Divider()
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
            if let picker { PickerView(model: picker, onClose: close) }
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

/// Diagnostics: Layout source and errors, index status. Grows in step 21.
struct DebugPanelView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            LabeledContent("Layout", value: model.layouts.source == .bundled ? "bundled default" : "user file")
            if let error = model.layouts.lastError {
                LabeledContent("Layout error") { Text(error.description).foregroundStyle(.red) }
            }
            LabeledContent("Unsorted Sessions", value: "\(model.sidebar.unsortedCount)")
            if let error = model.lastIndexError {
                LabeledContent("Index error") { Text(error).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
    }
}
