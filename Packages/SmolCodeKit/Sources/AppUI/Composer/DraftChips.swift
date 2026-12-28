import AppCore
import AppKit
import Git
import Layouts
import SwiftUI

/// A new Session's folder, changeable until the first prompt (ADR 0047): No folder, recent folders (with
/// search) or any folder. Like the desktop app's folder menu under the composer.
struct FolderChip: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    let id: SessionID
    @State private var open = false

    var body: some View {
        let folder = model.drafts[id]?.folder
        Button { open = true } label: {
            CardIcon(symbol: folder == nil ? "folder.badge.questionmark" : "folder")
            HStack(spacing: theme.spacing.xs) {
                Text(folder?.lastPathComponent ?? "No folder").lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.ui(size: theme.type.glyph, weight: .semibold))
            }
        }
        .buttonStyle(CardRowButtonStyle())
        .help(folder.map { "Works in \($0.path)" } ?? "No folder: \(model.agentName(id)) works in a scratch folder of its own")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            FolderPicker(model: model, id: id) { open = false }
        }
    }
}

private struct FolderPicker: View {
    let model: AppModel
    let id: SessionID
    let close: () -> Void
    @State private var picker: PickerModel?

    static let noFolder = "\u{1}none"
    static let openFolder = "\u{1}open"

    var body: some View {
        Group { if let picker { PickerView(model: picker, onClose: close).frame(width: 340, height: 320) } }
            .onAppear {
                picker = PickerModel(placeholder: "Search folders", source: { entries() }, recency: { [:] }) { entry in
                    close()
                    switch entry.id {
                    case Self.noFolder: model.setDraftFolder(nil, for: id)
                    case Self.openFolder:
                        // Not modal, and after the popover is gone: a modal panel run from inside a SwiftUI
                        // action could leave the app spinning (the freeze reported on 2026-11-27).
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
                    default: model.setDraftFolder(URL(fileURLWithPath: entry.id), for: id)
                    }
                }
            }
    }

    @MainActor private func entries() -> [PickerEntry] {
        let current = model.drafts[id]?.folder?.path
        var list = [PickerEntry(id: Self.noFolder, title: "No folder", subtitle: "A scratch folder of its own",
                                symbol: "folder.badge.questionmark", chosen: current == nil)]
        list += model.drafts.folderChoices(in: model.workspaces.currentID).map { path in
            PickerEntry(id: path, title: URL(fileURLWithPath: path).lastPathComponent,
                        subtitle: (path as NSString).abbreviatingWithTildeInPath,
                        symbol: "folder", keywords: path, chosen: path == current)
        }
        list.append(PickerEntry(id: Self.openFolder, title: "Open Folder…", symbol: "folder.badge.plus", keywords: "open browse"))
        return list
    }
}

/// A new Session's branch (ADR 0060): stay on the checked-out branch, switch the folder to another, or work
/// in a new worktree made from it. Applied at the first prompt. Shown only when the folder is in git.
struct BranchChip: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    let id: SessionID
    @State private var open = false

    var body: some View {
        let draft = model.drafts[id]
        let branch = draft?.branch ?? draft?.repo?.currentBranch ?? "Detached"
        let worktree = draft?.worktree == true
        Button { open = true } label: {
            CardIcon(symbol: worktree ? "square.split.bottomrightquarter" : "arrow.triangle.branch")
            HStack(spacing: theme.spacing.xs) {
                Text(worktree ? "\(branch) · New worktree" : branch).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.ui(size: theme.type.glyph, weight: .semibold))
            }
        }
        .buttonStyle(CardRowButtonStyle())
        .help(worktree ? "\(model.agentName(id)) works in a new worktree made from \(branch); the folder stays as it is"
                       : "The branch \(model.agentName(id)) works on. Another branch is checked out at the first message.")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            BranchPicker(model: model, id: id) { open = false }
        }
    }
}

private struct BranchPicker: View {
    @Environment(\.theme) private var theme
    let model: AppModel
    let id: SessionID
    let close: () -> Void
    @State private var picker: PickerModel?
    @State private var worktree = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            Toggle(isOn: $worktree) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("New worktree")
                    Text("Work on a copy; the folder stays on its branch").font(.ui(.caption)).foregroundStyle(.textSecondary)
                }
            }
            .toggleStyle(.switch).controlSize(.small)
            .padding(.horizontal, theme.spacing.ml).padding(.top, theme.spacing.m).padding(.bottom, theme.spacing.xs)
            .onChange(of: worktree) { _, on in
                let draft = model.drafts[id]
                model.drafts.setBranch(draft?.branch ?? draft?.repo?.currentBranch, worktree: on, for: id)
                picker?.refresh()
            }
            if let failure {
                Text(failure).font(.ui(.callout)).foregroundStyle(.textSecondary).padding(theme.spacing.ml)
                Spacer(minLength: 0)
            } else if let picker {
                PickerView(model: picker, onClose: close)
            } else {
                ProgressView().controlSize(.small).frame(maxHeight: .infinity)
            }
        }
        .frame(width: 340, height: 320)
        .task {
            worktree = model.drafts[id]?.worktree ?? false
            guard let repo = model.drafts[id]?.repo else { return }
            do {
                let branches = try await repo.branches()
                picker = PickerModel(placeholder: "Search branches", source: { entries(branches) }, recency: { [:] }) { entry in
                    close()
                    model.drafts.setBranch(entry.id, worktree: model.drafts[id]?.worktree ?? false, for: id)
                }
            } catch {
                failure = "Couldn't list branches: \(error)"
            }
        }
    }

    @MainActor private func entries(_ branches: [String]) -> [PickerEntry] {
        let draft = model.drafts[id]
        let head = draft?.repo?.currentBranch
        let chosen = draft?.branch ?? head
        return branches.map { name in
            PickerEntry(id: name, title: name, detail: name == head ? "checked out" : nil,
                        symbol: "arrow.triangle.branch", keywords: name, chosen: name == chosen)
        }
    }
}
