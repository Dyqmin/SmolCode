import AppCore
import Git
import Layouts
import Runners
import SessionIndex
import SwiftUI

// Where the selected Session runs, for the header's details line and Session details (ADR 0091).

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
        let folder = record?.cwd ?? drafts[id]?.folder?.path ?? drafts.newSessions[id]?.path
        if let folder {
            let scratch = drafts.isScratchFolder(folder)
            if let worktree = worktree(at: folder) {
                facts.append(SessionFact(icon: "square.split.bottomrightquarter",
                                         text: "\(worktree.mainRepo?.lastPathComponent ?? "Worktree") (worktree)",
                                         help: (folder as NSString).abbreviatingWithTildeInPath))
            } else {
                facts.append(SessionFact(icon: "folder", text: scratch ? DraftStore.noFolderSectionName : URL(fileURLWithPath: folder).lastPathComponent,
                                         help: (folder as NSString).abbreviatingWithTildeInPath))
            }
        } else if drafts[id] != nil {
            facts.append(SessionFact(icon: "folder", text: DraftStore.noFolderSectionName, help: "Starts in a scratch folder of its own"))
        }
        if let branch = record?.gitBranch, !branch.isEmpty, branch != "HEAD" {
            facts.append(SessionFact(icon: "arrow.triangle.branch", text: branch, help: "Git branch at the last reply"))
        }
        if let raw = driver(of: id).pickedModel(id) ?? record?.model, !raw.isEmpty, raw != "<synthetic>" {
            facts.append(SessionFact(icon: "cpu", text: ModelName.display(raw), help: raw))
        }
        // A Session runs under the Account that holds its transcript (ADR 0109); said when that isn't the
        // Workspace's, so a run under another login is never a surprise.
        let account = accounts.account(of: id)
        if account.key != accounts.workspaceAccount(account.harness).key {
            facts.append(SessionFact(icon: "person.crop.circle", text: account.name,
                                     help: "Runs under \(account.name) (\(accounts.folderText(of: account))), not this Workspace's Account"))
        }
        return facts
    }
}

extension AppModel {
    /// The worktree `folder` is in: one in a repo's `.claude/worktrees` (whoever made it) or in the app's old
    /// `Worktrees/`. Read from files only.
    func worktree(at folder: String) -> AppWorktree? {
        if let path = RepoWorktrees.worktree(holding: folder) { return AppWorktree.at(URL(fileURLWithPath: path)) }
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

    /// The model under the field (ADR 0175): a model with its version ("Opus 5.5"), never "Default".
    /// - `chosen`: the alias or ID picked for the Session; nil is none (`default`).
    /// - `catalog`: the Account's model list, once known.
    /// - `lastReply`: the model ID of the Session's last reply.
    static func label(chosen: String?, catalog: ModelCatalog?, lastReply: String?) -> String {
        let reply = lastReply.flatMap { $0.hasPrefix("claude-") ? $0 : nil }
        guard let chosen else {
            // None chosen: what the Session ran, else what a process without `--model` runs.
            if let reply { return name(ofModel: reply, catalog) }
            if let catalog { return label(chosen: catalog.modelWithoutChoice, catalog: catalog, lastReply: nil) }
            return "Model"
        }
        var base = chosen
        var suffix = ""
        if let bracket = chosen.firstIndex(of: "[") {
            base = String(chosen[..<bracket])
            suffix = " (" + chosen[bracket...].dropFirst().dropLast().uppercased() + ")"
        }
        if base == "opusplan" { return label(chosen: "opus", catalog: catalog, lastReply: lastReply) + " Plan" }
        if let id = catalog?.resolvedModel(for: base) ?? (base.hasPrefix("claude-") ? base : nil) {
            return name(ofModel: id, catalog) + suffix
        }
        // Not in the list, or no list yet: the reply's model when it's of the chosen family (or `best`).
        if let reply, base == "best" || family(reply) == base { return name(ofModel: reply, catalog) + suffix }
        return base == "default" ? "Model" : display(base) + suffix
    }

    /// The CLI's name for a full model ID when the list has it, else one made from the ID.
    static func name(ofModel id: String, _ catalog: ModelCatalog?) -> String {
        catalog?.displayName(forModel: id) ?? display(id)
    }

    /// `claude-opus-5-5` → `opus`.
    static func family(_ id: String) -> String? {
        id.split(separator: "-").map(String.init).first { $0 != "claude" }
    }
}
