import Files
import Layouts
import SwiftUI

/// The side pane's Changes tab (ADRs 0145, 0196): the open diffs across the top, then the shown file's diff under its path
/// and controls, and, trailing, the files the Session changed or git's, which can be hidden.
struct ChangesPanel: View {
    let folder: URL
    @Environment(AppModel.self) private var model
    @AppStorage("changesListWidth") private var listWidth: Double = 260
    @AppStorage("changesListShown") private var listShown = true

    var body: some View {
        let files = model.changedFiles
        FilesSplit(files: files, listWidth: $listWidth, listShown: listShown) {
            ListToggle(shown: $listShown, name: "Changed Files")
        } pathRow: { path in
            DiffRow(files: files, path: path) { model.openChangedFile() }
        }
        .onChange(of: model.changesPanelOpen, initial: true) { _, shown in files.showing = shown }
        .onChange(of: model.changes.version, initial: true) { files.setSessionChanges(model.changes.files) }
        .task(id: folder) { files.attach(folder) }
        // The Session's changes follow the transcript while they show: read again a moment after it stops growing.
        .task(id: showsSessionChanges ? model.transcript?.generation : nil) {
            guard showsSessionChanges else { return }
            if model.changes.files != nil { try? await Task.sleep(for: .milliseconds(500)) }
            guard !Task.isCancelled else { return }
            await model.loadChanges()
        }
        .onDisappear { files.detach() }
    }

    /// Not while another of the pane's tabs shows.
    private var showsSessionChanges: Bool {
        model.changesPanelOpen && (model.changedFiles.mode == .session || model.changedFiles.selected?.mode == .session)
    }
}

/// The row over a diff: the file's path, its counts (or that nothing changed), a note when some of the Session's edits
/// aren't in the file any more, the previous and next change, the whole file or just the changes, and the file as it is.
/// The path is cut first; where the buttons don't fit either, they're in the ⋯ menu.
private struct DiffRow: View {
    let files: FilesModel
    let path: String
    let openFile: () -> Void
    @Environment(\.theme) private var theme

    /// Nil until it's worked out.
    private var diff: LineChanges? { files.selectedFile.flatMap(files.diff(for:)) }
    private var hasChanges: Bool { diff?.isEmpty == false }
    private var foldTitle: String { files.wholeFile ? "Fold Unchanged Lines" : "Show Whole File" }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.spacing.xxs) {
                pathBar(ideal: 90)  // raw: about a file name; less than that and the buttons go in the menu
                counts
                if hasChanges {
                    button("Previous Change", "chevron.up") { files.showChange(-1) }
                    button("Next Change", "chevron.down") { files.showChange(1) }
                }
                button(foldTitle, files.wholeFile ? "arrow.down.and.line.horizontal.and.arrow.up" : "arrow.up.and.line.horizontal.and.arrow.down",
                       help: files.wholeFile ? "Show only the changes and the lines around them" : "Show the unchanged lines too") {
                    files.wholeFile.toggle()
                }
                button("Open File", "doc.text", help: "Open the file as it is, in Files", action: openFile)
                FileActionsMenu(files: files, path: path)
            }
            HStack(spacing: theme.spacing.xxs) {
                pathBar(ideal: 0)
                counts
                FileActionsMenu(files: files, path: path) {
                    if hasChanges {
                        Button("Previous Change") { files.showChange(-1) }
                        Button("Next Change") { files.showChange(1) }
                    }
                    Button(foldTitle) { files.wholeFile.toggle() }
                    Button("Open File", action: openFile)
                    Divider()
                }
            }
        }
    }

    /// Its ideal width isn't the path's, or a long path would put the buttons in the menu.
    private func pathBar(ideal: CGFloat) -> some View {
        PathBar(files: files, path: path)
            .frame(minWidth: 0, idealWidth: ideal, maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var counts: some View {
        if let diff {
            Group {
                if diff.isEmpty {
                    Text("No changes").foregroundStyle(.textSecondary)
                } else {
                    DiffCounts(added: diff.addedCount, removed: diff.removedCount)
                }
            }
            .font(.uiMono(size: theme.type.uiCaption))
            .fixedSize()
            .padding(.trailing, theme.spacing.xs)
            if diff.unplaced > 0 {
                Image(systemName: "info.circle").foregroundStyle(.textSecondary)
                    .help("\(diff.unplaced) of this Session's edits to this file aren't in it any more: it changed since.")
                    .padding(.trailing, theme.spacing.xs)
            }
        }
    }

    private func button(_ title: String, _ symbol: String, help: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
            .labelStyle(.iconOnly).buttonStyle(.chromeGhost)
            .help(help ?? title)
    }
}
