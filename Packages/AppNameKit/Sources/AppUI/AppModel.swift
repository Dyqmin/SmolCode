import AppCore
import Darwin
import Foundation
import GRDB
import Layouts
import ReadModel
import SessionIndex

/// Where the app's own data lives. Nothing here is under `~/.claude`.
public struct AppPaths: Sendable {
    public var claudeProjects: URL
    public var support: URL

    public var indexDatabase: URL { support.appending(path: "index.sqlite") }
    public var layouts: URL { support.appending(path: "Layouts") }

    public static var standard: AppPaths {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: AppIdentity.supportFolderName)
        return AppPaths(claudeProjects: home.appending(path: ".claude/projects"), support: support)
    }
}

/// Top-level state for one window. State flows down from the index (ADR 0005); views send intents up.
/// Launching and browsing spawn no process (principle 1).
@MainActor @Observable
public final class AppModel {
    public let paths: AppPaths
    public let store: SessionIndexStore
    @ObservationIgnored public let indexer: SessionIndexer
    public let layouts: LayoutStore
    public let toggles = ToggleState()
    public let motion = MotionSettings()

    public private(set) var sessions: [SessionRecord] = []
    public var selectedSessionID: SessionID?
    public private(set) var indexing = false
    public private(set) var lastIndexError: String?

    @ObservationIgnored private var watcher: ProjectsWatcher?
    @ObservationIgnored private var sessionsObservation: AnyDatabaseCancellable?

    public init(paths: AppPaths = .standard, inMemoryIndex: Bool = false) throws {
        self.paths = paths
        store = inMemoryIndex ? try SessionIndexStore() : try SessionIndexStore(path: paths.indexDatabase.path)
        indexer = SessionIndexer(store: store, projectsRoot: paths.claudeProjects)
        layouts = LayoutStore(folder: paths.layouts)
    }

    public var selectedSession: SessionRecord? {
        guard let id = selectedSessionID else { return nil }
        return sessions.first { $0.id == id.rawValue }
    }

    /// Starts observing the index, the file watcher and background indexing. Spawns no process.
    public func start() {
        observeSessions()
        layouts.startWatching()
        let indexer = indexer
        watcher = ProjectsWatcher(root: paths.claudeProjects) { [weak self] urls in
            Task {
                _ = try? await indexer.filesChanged(urls)
                await self?.consumeSelectedIfDirty()
            }
        }
        watcher?.start()
        Task { await indexInBackground() }
    }

    private func observeSessions() {
        let observation = ValueObservation.tracking { db in
            try SessionRecord.order(Column("lastActivityAt").desc, Column("id")).fetchAll(db)
        }
        sessionsObservation = observation.start(in: store.db, scheduling: .async(onQueue: .main)) { [weak self] error in
            MainActor.assumeIsolated { self?.lastIndexError = String(describing: error) }
        } onChange: { [weak self] sessions in
            MainActor.assumeIsolated { self?.sessions = sessions }
        }
    }

    /// Cold or warm scan, then the idle metadata pass, off the main actor.
    func indexInBackground() async {
        indexing = true
        defer { indexing = false }
        do {
            _ = try await indexer.scan()
            _ = try await indexer.consumeDirty()
        } catch {
            lastIndexError = String(describing: error)
        }
        // Indexing churns through many short-lived buffers. Hand the freed pages back so the steady-state
        // footprint reflects what's on screen, not the launch work (principles.md, memory budget).
        malloc_zone_pressure_relief(nil, 0)
    }

    /// The open Session's new bytes are consumed at once; others stay dirty until idle (read-model.md).
    func consumeSelectedIfDirty() async {
        guard let id = selectedSessionID, sessions.first(where: { $0.id == id.rawValue })?.dirty == true else { return }
        _ = try? await indexer.consume(id)
    }

    public func select(_ id: SessionID?) {
        selectedSessionID = id
        guard let id else { return }
        Task { _ = try? await indexer.consume(id) }
    }
}
