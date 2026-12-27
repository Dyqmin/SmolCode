import CoreServices
import Foundation
import Git

/// FSEvents on a folder while the Files panel is open (ADR 0112): folder-level events, coalesced over `latency`
/// seconds, delivered as the changed folders' paths relative to it ("" is the folder itself). Anything below a changed folder may
/// have changed too: one moved into place, or events FSEvents dropped (it then names the folder to scan again).
/// Changes in `.claude/worktrees` are left out: other Sessions' checkouts (ADR 0204). It only observes.
public final class FolderWatcher: @unchecked Sendable {
    public typealias Handler = @Sendable ([String]) -> Void

    private let folder: URL
    /// The folder's path as given and with its links resolved, which is how FSEvents reports it.
    private let roots: [String]
    private let latency: TimeInterval
    private let handler: Handler
    private let queue = DispatchQueue(label: "FolderWatcher", qos: .utility)
    private static let onQueue = DispatchSpecificKey<ObjectIdentifier>()
    private var stream: FSEventStreamRef?

    public init(folder: URL, latency: TimeInterval = 1, handler: @escaping Handler) {
        self.folder = folder
        var roots = [folder.path]
        if let real = realpath(folder.path, nil) {
            roots.insert(String(cString: real), at: 0)
            free(real)
        }
        self.roots = roots
        self.latency = latency
        self.handler = handler
        queue.setSpecific(key: Self.onQueue, value: ObjectIdentifier(queue))
    }

    /// What a callback needs. The stream keeps it, so one still running when the watcher goes uses nothing that's gone.
    private final class Callback: Sendable {
        let roots: [String], handler: Handler
        init(_ roots: [String], _ handler: @escaping Handler) { (self.roots, self.handler) = (roots, handler) }
    }

    deinit { stop() }

    public func start() {
        guard stream == nil else { return }
        let own = Unmanaged.passRetained(Callback(roots, handler))
        defer { own.release() }  // the stream has retained it by then
        var context = FSEventStreamContext(
            version: 0, info: own.toOpaque(),
            retain: { info in info.map { UnsafeRawPointer(Unmanaged<Callback>.fromOpaque($0).retain().toOpaque()) } },
            release: { info in if let info { Unmanaged<Callback>.fromOpaque(info).release() } }, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
            let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            let changes = Set(array.prefix(count).map { FolderWatcher.relative($0, roots: watcher.roots) }
                .filter { !RepoWorktrees.contains($0) })
            if !changes.isEmpty { watcher.handler(Array(changes)) }
        }
        guard let s = FSEventStreamCreate(nil, callback, &context, [folder.path] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                                          FSEventStreamCreateFlags(flags))
        else { return }
        // Kept out at the source, so a build in another worktree doesn't wake the app.
        FSEventStreamSetExclusionPaths(s, roots.map { $0 + "/" + RepoWorktrees.folder } as CFArray)
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
    }

    /// An event's path relative to the watched folder; one outside it (a parent rescanned, a path spelled another
    /// way) means anything may have changed.
    static func relative(_ path: String, roots: [String]) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        for root in roots {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if path.hasPrefix(prefix) { return String(path.dropFirst(prefix.count)) }
        }
        return ""
    }

    public func stop() {
        guard let s = stream else { return }
        // On the callbacks' queue: WatchRoot's callback for a renamed folder can still be running when this is
        // called from another thread.
        let end = {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
        // Called from a handler, this is that queue already, and FSEvents still uses the stream until the callback returns.
        if DispatchQueue.getSpecific(key: Self.onQueue) == ObjectIdentifier(queue) { queue.async(execute: end) } else { queue.sync(execute: end) }
        stream = nil
    }
}
