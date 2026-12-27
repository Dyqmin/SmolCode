import AppCore
import Git
import SessionIndex
import SwiftUI

/// One worktree the app made, with what removing it would lose (ADR 0061).
struct WorktreeRow: Identifiable, Equatable {
    var id: String { worktree.id }
    let worktree: AppWorktree
    /// The Session that runs in it (by cwd), if any.
    let session: SessionID?
    let sessionTitle: String?
    /// A process of ours runs there: removal is refused.
    let running: Bool
    /// Changed files (untracked included); nil when git couldn't tell.
    let changedFiles: Int?
    /// Commits only on the worktree's branch; nil when git couldn't tell.
    let unmergedCommits: Int?
}

extension AppModel {
    /// Worktrees the app made in repos' `.claude/worktrees`, which it shares with Claude Code and its desktop app: only
    /// ours are listed, so removing never offers someone else's.
    private var madeWorktrees: [String] {
        get { defaults.object(forKey: "madeWorktrees") as? [String] ?? [] }
        set { defaults.set(newValue, forKey: "madeWorktrees") }
    }

    func rememberWorktree(_ path: URL) {
        // Those removed since, here or by hand, go.
        madeWorktrees = madeWorktrees.filter { FileManager.default.fileExists(atPath: $0) && $0 != path.path } + [path.path]
    }

    /// The worktrees the app made, in the repos and in its old `Worktrees` folder, with their Sessions and git state. Runs `git status` and
    /// `git rev-list` once per worktree, only when the list is opened.
    func worktreeRows() async -> [WorktreeRow] {
        let worktrees = AppWorktree.list(in: paths.worktrees, made: madeWorktrees.map { URL(fileURLWithPath: $0) })
        guard !worktrees.isEmpty else { return [] }
        let records = (try? store.sessions()) ?? []
        var rows: [WorktreeRow] = []
        for w in worktrees {
            let path = PathNormalizer.normalize(w.path.path)
            let record = records.first { $0.cwd.map(PathNormalizer.normalize) == path }
            let id = record.map { SessionID($0.id) }
                ?? drafts.newSessions.first { PathNormalizer.normalize($0.value.path) == path }?.key
            let running = id.map { runtimes[$0]?.runner.isProcessRunning == true || terminals[$0]?.isProcessRunning == true } ?? false
            rows.append(WorktreeRow(worktree: w, session: id, sessionTitle: record.flatMap { workspaces.sidebar.names[$0.id] ?? $0.title ?? $0.firstPrompt },
                                    running: running, changedFiles: await w.changedFiles(),
                                    unmergedCommits: await w.unmergedCommits()))
        }
        return rows
    }

    /// Removes a worktree and, when nothing would be lost, its branch. Returns a note for the list, or throws
    /// git's refusal.
    func removeWorktree(_ row: WorktreeRow, force: Bool) async throws -> String? {
        if row.running { throw GitRepo.Failure(message: "Its Session is running. Stop it first.") }
        if shellTerminalOpen(in: row.worktree.path) {
            throw GitRepo.Failure(message: "A terminal is open in it. Close its tab in the side pane first.")
        }
        let kept = try await row.worktree.remove(force: force)
        guard kept, let branch = row.worktree.branch else { return nil }
        return "Kept the branch \(branch): it has commits no other branch has. Delete it with git branch -D \(branch)."
    }
}

/// Worktrees the app made for new Sessions: where they are, their Session, what removing would lose.
/// Opened from Session ▸ Worktrees… (ADR 0061).
struct WorktreesSheet: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [WorktreeRow]?
    @State private var confirming: WorktreeRow?
    @State private var note: String?
    @State private var busy: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Worktrees").font(.ui(.title3).weight(.semibold)).padding([.horizontal, .top], theme.spacing.l)
            Text("Made for new Sessions, in each repo's \(RepoWorktrees.folder). Removing one deletes its folder; its branch goes too unless it has commits of its own.")
                .font(.ui(.callout)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, theme.spacing.l).padding(.top, theme.spacing.xs).padding(.bottom, theme.spacing.m)
            Hairline()
            Group {
                if let rows, rows.isEmpty {
                    ContentUnavailableView("No worktrees", systemImage: "square.split.bottomrightquarter",
                                           description: Text("Turn on New worktree in a new Session's branch chip."))
                } else if let rows {
                    List(rows) { row in line(row) }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minHeight: 260)
            if let note {
                Label(note, systemImage: "info.circle").font(.ui(.callout)).foregroundStyle(.textSecondary)
                    .padding(.horizontal, theme.spacing.l).padding(.top, theme.spacing.m)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(theme.spacing.l)
        }
        .frame(width: 560)
        .task { rows = await model.worktreeRows() }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            presenting: confirming) { row in
            Button("Remove Worktree", role: .destructive) { remove(row, force: true) }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text(loss(row))
        }
    }

    private var confirmTitle: String {
        "Remove \(confirming?.worktree.path.lastPathComponent ?? "worktree")?"
    }

    private func line(_ row: WorktreeRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.spacing.m) {
            Image(systemName: row.worktree.mainRepo == nil ? "exclamationmark.triangle" : "square.split.bottomrightquarter")
                .foregroundStyle(.textSecondary)
            VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                Text(heading(row)).lineLimit(1)
                Text(details(row)).font(.ui(.caption)).foregroundStyle(.textSecondary).lineLimit(2)
                Text((row.worktree.path.path as NSString).abbreviatingWithTildeInPath)
                    .font(.ui(.caption)).foregroundStyle(.textSecondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let id = row.session {
                Button("Open") { model.select(id); dismiss() }.controlSize(.small)
            }
            Menu {
                FolderActions(folder: row.worktree.path)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button).menuIndicator(.hidden).controlSize(.small).fixedSize()
            .help("Show in Finder, open in an editor or copy the path").accessibilityLabel("Folder actions")
            if busy == row.id {
                ProgressView().controlSize(.small)
            } else {
                Button("Remove…") {
                    if (row.changedFiles ?? 0) > 0 || row.worktree.mainRepo == nil { confirming = row } else { remove(row, force: false) }
                }
                .controlSize(.small)
                .disabled(row.running)
                .help(row.running ? "Its Session is running. Stop it first." : "Delete the worktree's folder")
            }
        }
        .padding(.vertical, theme.spacing.xs)
    }

    private func heading(_ row: WorktreeRow) -> String {
        let repo = row.worktree.mainRepo?.lastPathComponent ?? row.worktree.path.lastPathComponent
        return [repo, row.worktree.branch].compactMap { $0 }.joined(separator: " · ")
    }

    private func details(_ row: WorktreeRow) -> String {
        guard row.worktree.mainRepo != nil else { return "Not a worktree any more (its repo moved or was deleted)" }
        var parts: [String] = []
        if row.running { parts.append("Running") }
        if let title = row.sessionTitle { parts.append(title) } else if row.session == nil { parts.append("No Session") }
        switch row.changedFiles {
        case 0?: parts.append("No changes")
        case let n?: parts.append(n == 1 ? "1 changed file" : "\(n) changed files")
        case nil: break
        }
        if let n = row.unmergedCommits, n > 0 { parts.append(n == 1 ? "1 commit only here" : "\(n) commits only here") }
        return parts.joined(separator: " · ")
    }

    private func loss(_ row: WorktreeRow) -> String {
        guard row.worktree.mainRepo != nil else { return "Its folder is deleted." }
        let n = row.changedFiles ?? 0
        return "\(n == 1 ? "1 file has" : "\(n) files have") changes that aren't committed. They'll be lost."
    }

    private func remove(_ row: WorktreeRow, force: Bool) {
        busy = row.id
        Task {
            do { note = try await model.removeWorktree(row, force: force) } catch { note = "Couldn't remove it: \(error)" }
            busy = nil
            rows = await model.worktreeRows()
        }
    }
}
