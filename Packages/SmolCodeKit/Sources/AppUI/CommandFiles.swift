import CommandSystem
import Foundation

/// A harness's commands as its files have them: read off the main actor, and again when they change. Starts no process.
@MainActor
final class CommandFiles {
    private var watcher: CommandDiscoveryWatcher?
    /// The discovery running now. A new one cancels it, so quick switches don't stack scans of every plugin's files,
    /// and an older result never lands over a newer one.
    private var scan: Task<Void, Never>?

    /// Calls `found` with what's there now, and after each change. The same roots again change nothing.
    func read<Roots: CommandRoots>(_ roots: Roots, found: @escaping @MainActor ([CommandEntry]) -> Void) {
        guard watcher?.roots as? Roots != roots else { return }
        scan?.cancel()
        scan = Task.detached(priority: .utility) {
            let entries = roots.discover()
            guard !Task.isCancelled else { return }  // a cancelled scan is incomplete
            await MainActor.run { if !Task.isCancelled { found(entries) } }
        }
        watcher?.stop()
        let watcher = CommandDiscoveryWatcher(roots: roots) { [weak self] entries in
            Task { @MainActor in
                guard self?.watcher?.roots as? Roots == roots else { return }
                found(entries)
            }
        }
        self.watcher = watcher
        watcher.start()
    }

    deinit { scan?.cancel() }
}
