import AppCore
import Foundation
import Observation
import Runners
import SessionIndex

/// Forks before their first prompt (ADRs 0039, 0176): where each starts from. Its harness makes it when that prompt goes out; until then
/// nothing runs and nothing is written. Side chats and moved tasks are forks too, begun by their own features.
@MainActor @Observable
final class ForkCoordinator {
    struct Needs {
        var folder: @MainActor (SessionID) -> URL?
        var transcriptFile: @MainActor (SessionID) -> URL?
        /// A new Session in a folder and Section, selected.
        var newSession: @MainActor (_ folder: URL, _ section: Int64?) -> SessionID
        var select: @MainActor (SessionID) -> Void
        /// Shows an error.
        var show: @MainActor (String) -> Void
    }

    /// New Sessions that start as a fork: the parent and, for "Fork from Here", the message to cut after.
    private(set) var pending: [SessionID: PendingFork] = [:]
    /// The ones not filed yet: they join the parent's Section once, at the first prompt (ADR 0049).
    @ObservationIgnored private var toFile: Set<SessionID> = []

    @ObservationIgnored private let store: SessionIndexStore
    @ObservationIgnored private let harnesses: HarnessRegistry
    @ObservationIgnored private let drafts: DraftStore
    @ObservationIgnored private let workspaces: WorkspaceStore
    @ObservationIgnored private let composer: ComposerStore
    @ObservationIgnored private let needs: Needs

    init(store: SessionIndexStore, harnesses: HarnessRegistry, drafts: DraftStore, workspaces: WorkspaceStore, composer: ComposerStore, needs: Needs) {
        self.store = store
        self.harnesses = harnesses
        self.drafts = drafts
        self.workspaces = workspaces
        self.composer = composer
        self.needs = needs
    }

    subscript(_ id: SessionID) -> PendingFork? { pending[id] }

    /// Starts a fork of `parent` in the composer (ADR 0039). `message` (a line's uuid) forks from there,
    /// dropping what came after it. `draft` and `images` go into the composer (a fork from your message, ADR 0059); with a
    /// draft and no `message` (your first message) there's nothing to keep, so it's a new Session in the same
    /// folder. Nothing runs until the first prompt is sent.
    func fork(_ parent: SessionID, at message: String? = nil, draft: String? = nil, images: [ShownImage] = []) async {
        guard let folder = needs.folder(parent) else { return needs.show("Couldn't fork: the Session's folder is unknown.") }
        let id: SessionID
        if draft != nil, message == nil {
            id = needs.newSession(folder, (try? store.assignment(of: parent))??.sectionId)
            // The parent's agent, whichever was picked last for new Sessions.
            harnesses.begin(id, with: harnesses.harness(of: parent))
            harnesses.driver(of: id).inherit(from: parent, to: id, as: .fork)
        } else {
            let point: ForkPoint
            do { point = try await harnesses.driver(of: parent).forkPoint(of: parent, at: message, in: needs.transcriptFile(parent)) } catch {
                return needs.show((error as? HarnessRefusal)?.reason ?? "Couldn't fork: \(error)")
            }
            id = SessionLaunch.newSession().sessionID
            begin(id, from: parent, in: folder, at: point, as: .fork)
            toFile.insert(id)
            needs.select(id)
        }
        // The message it starts from.
        if let draft { composer.prefill = draft }
        if !images.isEmpty { Task { await composer.bringBack(images, to: id) } }
    }

    /// `id` will be a fork of `parent`, with its harness and settings.
    func begin(_ id: SessionID, from parent: SessionID, in folder: URL, at point: ForkPoint = ForkPoint(), as use: HarnessInheritance) {
        harnesses.set(harnesses.harness(of: parent), of: id)
        harnesses.driver(of: id).inherit(from: parent, to: id, as: use)
        drafts.place(id, in: folder)
        cut(id, from: parent, at: point)
    }

    /// Where a new Session that has its folder and settings already starts from.
    func cut(_ id: SessionID, from parent: SessionID, at point: ForkPoint) { pending[id] = PendingFork(from: parent, point: point) }

    /// At its first prompt a fork made here joins its parent's Section (ADR 0049: only Sessions started in the
    /// app or imported are in a Workspace).
    func file(_ id: SessionID) {
        guard toFile.remove(id) != nil, let parent = pending[id]?.from,
              let section = (try? store.assignment(of: parent)) ?? nil else { return }
        workspaces.moveSession(id, toSection: section.sectionId)
    }
}
