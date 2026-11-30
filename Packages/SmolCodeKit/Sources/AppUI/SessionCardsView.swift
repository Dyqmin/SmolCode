import AppCore
import Layouts
import ReadModel
import Git
import SessionIndex
import SwiftUI

/// Cards beside the transcript (ADR 0057): where the Session runs (folder, branch, model) and usage. They
/// are filled panels a shade above the window (ADR 0065), and sit in the margin right of the readable column, and hide when the
/// window is too narrow to keep them clear of it.
struct SessionCardsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.floatingInsets) private var insets
    @AppStorage(SessionCardsView.shownKey) private var shown = true
    @AppStorage(StatusItem.storageKey) private var stored = StatusItem.defaultValue

    static let shownKey = "sessionCardsShown"
    static let width: CGFloat = 240
    static let margin: CGFloat = 16

    /// Room for the readable column (with its side margins) and a card column on each side, so the centered
    /// column never moves and the cards never cover it.
    static func fits(width: CGFloat, readableWidth: CGFloat) -> Bool {
        width >= readableWidth + 48 + 2 * (Self.width + Self.margin)
    }

    var body: some View {
        if shown, model.selectedSessionID != nil, Self.fits(width: insets.width, readableWidth: theme.readableWidth) {
            VStack(alignment: .leading, spacing: theme.spacing.m) {
                SessionInfoCard()
                if !StatusItem.shown(stored).isEmpty {
                    Card(title: "Usage") { UsageRowsView() }
                }
            }
            .frame(width: Self.width)
            .padding(.top, insets.safeTop + theme.spacing.m)
            .padding(.trailing, Self.margin)
        }
    }
}

extension Color {
    /// Labels on Session cards: a step below body text, above `secondary` (visual-design.md).
    static let cardLabel = Color.primary.opacity(0.75)
}

/// A floating card: an optional small title over its rows.
struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: () -> Content
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.m) {
            if let title {
                Text(title).font(.system(size: theme.type.uiCaption, weight: .medium)).foregroundStyle(Color.cardLabel)
            }
            content()
        }
        .padding(theme.spacing.ml)
        .frame(maxWidth: .infinity, alignment: .leading)
        .filledPanel(theme)
    }
}

/// Folder, branch and model of the selected Session.
struct SessionInfoCard: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        let rows = model.sessionFacts
        let id = model.selectedSessionID
        let remote = model.canUseRemoteControl(id)
        if !rows.isEmpty || remote {
            Card {
                VStack(alignment: .leading, spacing: theme.spacing.s) {
                    ForEach(rows, id: \.icon) { row in
                        Label {
                            Text(row.text).lineLimit(1).truncationMode(.middle)
                        } icon: {
                            Image(systemName: row.icon).foregroundStyle(Color.cardLabel).frame(width: 16)
                        }
                        .font(.system(size: theme.type.ui))
                        .help(row.help)
                    }
                    if remote, let id {
                        Divider().padding(.vertical, theme.spacing.xxs)
                        RemoteControlSection(id: id)
                    }
                }
            }
        }
    }
}

struct SessionFact: Equatable {
    var icon: String
    var text: String
    var help: String
}

extension AppModel {
    /// The Session card's rows: folder, branch, model. Read from the index and the app's own choices.
    var sessionFacts: [SessionFact] {
        guard let id = selectedSessionID else { return [] }
        var facts: [SessionFact] = []
        let record = selectedSession
        let folder = record?.cwd ?? drafts[id]?.folder?.path ?? newSessions[id]?.path
        if let folder {
            let scratch = isScratchFolder(folder)
            if let worktree = worktree(at: folder) {
                facts.append(SessionFact(icon: "square.split.bottomrightquarter",
                                         text: "\(worktree.mainRepo?.lastPathComponent ?? "Worktree") (worktree)",
                                         help: (folder as NSString).abbreviatingWithTildeInPath))
            } else {
                facts.append(SessionFact(icon: "folder", text: scratch ? Self.noFolderSectionName : URL(fileURLWithPath: folder).lastPathComponent,
                                         help: (folder as NSString).abbreviatingWithTildeInPath))
            }
        } else if drafts[id] != nil {
            facts.append(SessionFact(icon: "folder", text: Self.noFolderSectionName, help: "Starts in a scratch folder of its own"))
        }
        if let branch = record?.gitBranch, !branch.isEmpty, branch != "HEAD" {
            facts.append(SessionFact(icon: "arrow.triangle.branch", text: branch, help: "Git branch at the last reply"))
        }
        if let raw = sessionModel(id) ?? record?.model, !raw.isEmpty, raw != "<synthetic>" {
            facts.append(SessionFact(icon: "cpu", text: ModelName.display(raw), help: raw))
        }
        return facts
    }
}

extension AppModel {
    /// The app's worktree at `folder` (one of `Worktrees/`), read from files only.
    func worktree(at folder: String) -> AppWorktree? {
        let root = PathNormalizer.normalize(paths.worktrees.path) + "/"
        guard PathNormalizer.normalize(folder).hasPrefix(root) else { return nil }
        return AppWorktree.at(URL(fileURLWithPath: folder))
    }
}

/// "claude-opus-5-5" → "Opus 5.5", "claude-sonnet-5-5[1m]" → "Sonnet 5.5 (1M)"; aliases ("opus") → "Opus".
enum ModelName {
    static func display(_ id: String) -> String {
        var base = id
        var suffix = ""
        if let bracket = id.firstIndex(of: "[") {
            base = String(id[..<bracket])
            suffix = " (" + id[bracket...].dropFirst().dropLast().uppercased() + ")"
        }
        var parts = base.split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        guard let name = parts.first else { return id }
        let version = parts.dropFirst().prefix { $0.allSatisfy(\.isNumber) && $0.count <= 2 }
        let title = name.prefix(1).uppercased() + name.dropFirst()
        return (version.isEmpty ? title : title + " " + version.joined(separator: ".")) + suffix
    }
}
