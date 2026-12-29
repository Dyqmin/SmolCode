import AppCore
import Foundation
import Git
import Observation
import SessionIndex

/// New Sessions the index doesn't know yet: what's chosen for each before its first prompt, the folder it works in until its transcript
/// appears, and the folders picked before (ADRs 0047, 0060, 0185). Starts nothing and files nothing: a draft's Section, transcript and agent
/// are others' to change when it's committed.
@MainActor @Observable
final class DraftStore {
    /// New Sessions before their first prompt: folder and Section can still change (ADR 0047).
    private var drafts: [SessionID: NewSessionDraft] = [:]
    /// New Sessions chosen in the UI that have no JSONL yet: their cwd. Forks, side chats and nested Sessions too, which are never drafts here.
    private(set) var newSessions: [SessionID: URL] = [:]

    /// Those whose folder git is switching: what's checked out there says nothing about what was picked.
    @ObservationIgnored var switching: Set<SessionID> = []

    @ObservationIgnored private let store: SessionIndexStore
    @ObservationIgnored private let defaults: UserDefaults
    /// Where No-folder Sessions get their folders.
    @ObservationIgnored private let scratch: URL

    /// The Section No-folder Sessions are filed in.
    static let noFolderSectionName = "No folder"

    init(store: SessionIndexStore, defaults: UserDefaults, scratch: URL) {
        self.store = store
        self.defaults = defaults
        self.scratch = scratch
    }

    /// The Session's draft; nil once its first prompt was sent.
    subscript(_ id: SessionID) -> NewSessionDraft? { drafts[id] }

    // MARK: Choices

    /// A new Session, its folder (nil: No folder) and Section still changeable.
    func begin(_ id: SessionID, folder: URL?, section: Int64? = nil) {
        drafts[id] = NewSessionDraft(folder: folder, sectionID: section, repo: folder.flatMap(GitRepo.find(containing:)))
        if let folder { newSessions[id] = folder }
    }

    /// Changes the folder, and drops what was chosen for the old one. False when the Session is no draft (any more).
    func setFolder(_ folder: URL?, for id: SessionID, in workspace: Int64?) -> Bool {
        guard var draft = drafts[id] else { return false }
        draft.folder = folder
        draft.repo = folder.flatMap(GitRepo.find(containing:))
        draft.branch = nil
        draft.base = nil
        draft.worktree = false
        draft.worktreePath = nil
        drafts[id] = draft
        newSessions[id] = folder
        remember(folder, in: workspace)
        return true
    }

    /// Picks the branch (nil: keep what's checked out), the one it's to be made from if it's new, and whether the Session
    /// gets its own worktree. Applied at the first prompt (`DraftCheckoutCoordinator`).
    func setBranch(_ branch: String?, from base: String? = nil, worktree: Bool, for id: SessionID) {
        guard var draft = drafts[id] else { return }
        draft.base = base
        draft.branch = branch == draft.repo?.currentBranch && !worktree && !switching.contains(id) ? nil : branch
        draft.worktree = worktree
        drafts[id] = draft
    }

    /// The worktree switch: the branch stays as picked.
    func setWorktree(_ on: Bool, for id: SessionID) {
        guard let draft = drafts[id] else { return }
        setBranch(draft.branch ?? draft.repo?.currentBranch, from: draft.base, worktree: on, for: id)
    }

    /// What was typed as the first prompt, for the name of the worktree it asked for.
    func setTask(_ text: String, for id: SessionID) {
        if drafts[id]?.worktree == true { drafts[id]?.task = text }
    }

    /// The worktree made from `folder` is there: it's the Session's cwd, and no retry makes another. Not when another folder was chosen
    /// meanwhile: the Session works in that one.
    func worktreeMade(at path: URL, from folder: URL, for id: SessionID) {
        guard drafts[id]?.folder == folder else { return }
        drafts[id]?.worktreePath = path
    }

    // MARK: The first prompt

    /// Ends the draft: its folder is fixed. No folder gets a scratch folder of its own (in the app's support folder, never under ~/.claude).
    /// Returns what was chosen and the Session's cwd; nil when there's no draft, so a second start changes nothing.
    func commit(_ id: SessionID, in workspace: Int64?) -> (draft: NewSessionDraft, cwd: URL)? {
        guard let draft = drafts.removeValue(forKey: id) else { return nil }
        let cwd: URL
        if let folder = draft.folder {
            cwd = draft.worktreePath ?? folder
        } else {
            cwd = scratch.appending(path: "\(Date().formatted(.iso8601.year().month().day()))-\(id.rawValue.prefix(8))")
            try? FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        }
        newSessions[id] = cwd
        remember(draft.folder, in: workspace)
        return (draft, cwd)
    }

    /// A new Session whose folder isn't the user's to choose: a fork, a side chat, a nested Session.
    func place(_ id: SessionID, in folder: URL) { newSessions[id] = folder }

    /// A nested Session's draft lasts only while its worktree is made: nothing in it is the user's to choose.
    func beginWorktree(_ id: SessionID, of folder: URL, in repo: GitRepo, task: String) {
        drafts[id] = NewSessionDraft(folder: folder, repo: repo, worktree: true, task: task)
    }

    /// Ends a draft without a start or a remembered folder.
    func discard(_ id: SessionID) { drafts[id] = nil }

    // MARK: Folders

    /// A No-folder Session's folder: ours (`Scratch/`) or the desktop app's (cli-facts, "Desktop No folder").
    func isScratchFolder(_ path: String) -> Bool {
        path.hasPrefix(scratch.path + "/") || path.contains("/Application Support/Claude/scratch-workspaces/")
    }

    /// The folder the top bar's + preselects in a Workspace (nil: No folder; ADR 0185): the one picked last there. With
    /// no pick yet, the one picked last anywhere if it's one of the Workspace's folders, else its first Section's.
    func preselectedFolder(in workspace: Int64?) -> URL? {
        func url(_ path: String) -> URL? { path.isEmpty ? nil : URL(fileURLWithPath: path) }
        let anywhere = defaults.string(forKey: "lastPickedFolder") ?? ""
        guard let ws = workspace else { return url(anywhere) }
        if let picked = lastPickedFolders["\(ws)"] { return url(picked) }
        let folders = ((try? store.sections(of: ws)) ?? []).compactMap(\.repoPath)
        if !anywhere.isEmpty, folders.contains(PathNormalizer.normalize(anywhere)) { return url(anywhere) }
        return folders.first.flatMap(url)
    }

    /// Folders for the composer's folder chip: picked recently, then the Workspace's repos, then folders of
    /// recent Sessions. Scratch folders of No-folder Sessions are left out.
    func folderChoices(in workspace: Int64?) -> [String] {
        var seen = Set<String>()
        let workspaceRepos = workspace.flatMap { try? store.repos(of: $0) } ?? []
        let recent = (try? store.recentFolders(limit: 20, excluding: scratch.path)) ?? []
        return ((defaults.stringArray(forKey: "recentFolders") ?? []) + workspaceRepos + recent)
            .filter { !$0.hasPrefix(scratch.path) && seen.insert($0).inserted }
    }

    /// The folder a typed or pasted path (`/…`, `~…`) leads to. Nil when it's no path, or no folder is there.
    static func folder(typed text: String) -> URL? {
        guard text.hasPrefix("/") || text.hasPrefix("~") else { return nil }
        let path = URL(fileURLWithPath: (text as NSString).expandingTildeInPath).standardizedFileURL.path
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// By Workspace ID; an empty path is No folder.
    private var lastPickedFolders: [String: String] {
        defaults.dictionary(forKey: "lastPickedFolders") as? [String: String] ?? [:]
    }

    /// The last pick, here and anywhere, and one of the recent folders.
    private func remember(_ folder: URL?, in workspace: Int64?) {
        defaults.set(folder?.path ?? "", forKey: "lastPickedFolder")
        if let workspace {
            defaults.set(lastPickedFolders.merging(["\(workspace)": folder?.path ?? ""]) { $1 }, forKey: "lastPickedFolders")
        }
        guard let folder else { return }
        var list = defaults.stringArray(forKey: "recentFolders") ?? []
        list.removeAll { $0 == folder.path }
        list.insert(folder.path, at: 0)
        defaults.set(Array(list.prefix(12)), forKey: "recentFolders")
    }
}
