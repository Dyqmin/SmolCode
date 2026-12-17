import CoreServices
import Foundation

/// Re-runs `CommandDiscovery` when the command, skill or plugin folders change. FSEvents coalesces events
/// over `latency`; events outside those folders (transcripts, `.claude/worktrees`, settings) are ignored.
/// It only observes and reads; it never writes.
public final class CommandDiscoveryWatcher: @unchecked Sendable {
    public typealias Handler = @Sendable ([CommandEntry]) -> Void

    public let roots: DiscoveryRoots
    private let latency: TimeInterval
    private let handler: Handler
    private let queue = DispatchQueue(label: "CommandDiscoveryWatcher", qos: .utility)
    private var stream: FSEventStreamRef?
    /// Real paths of the watched folders/files, for filtering events.
    private let relevant: [String]

    /// `handler` runs on a background queue with the fresh discovery result after each relevant change.
    public init(roots: DiscoveryRoots, latency: TimeInterval = 0.5, handler: @escaping Handler) {
        self.roots = roots
        self.latency = latency
        self.handler = handler
        self.relevant = CommandDiscovery.watchedPaths(roots).map { Self.realPath($0.path) }
    }

    deinit { stop() }

    public func start() {
        guard stream == nil, !relevant.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        // The paths themselves, existing or not: FSEvents reports one that appears later, and nothing around it, so
        // a build in a repo without `.claude` costs nothing (an ancestor watch got all of it). `WatchRoot` adds a
        // folder on the way being renamed (`.claude` moved away).
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                           | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<CommandDiscoveryWatcher>.fromOpaque(info).takeUnretainedValue()
            let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            if array.prefix(count).contains(where: watcher.isRelevant) {
                watcher.handler(CommandDiscovery.discover(watcher.roots))
            }
        }
        guard let s = FSEventStreamCreate(
            nil, callback, &context, relevant as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, FSEventStreamCreateFlags(flags))
        else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
    }

    public func stop() {
        guard let s = stream else { return }
        // On the callbacks' queue: WatchRoot's callback for a renamed folder can still be running when this is
        // called from another thread, and would use this object after it is freed.
        queue.sync {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
        stream = nil
    }

    /// Inside a watched path, or an ancestor of one (a folder on the way being created or renamed).
    func isRelevant(_ path: String) -> Bool {
        let path = path.hasSuffix("/") ? String(path.dropLast()) : path
        return relevant.contains { path == $0 || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }
    }

    /// FSEvents reports resolved paths (`/private/var/…`), so compare against `realpath` of the roots.
    /// For a path that doesn't exist yet, resolve its nearest existing ancestor and append the rest.
    static func realPath(_ path: String) -> String {
        var head = path, tail: [String] = []
        while head != "/" {
            if let resolved = realpath(head, nil) {
                defer { free(resolved) }
                return ([String(cString: resolved)] + tail.reversed()).joined(separator: "/")
            }
            tail.append((head as NSString).lastPathComponent)
            head = (head as NSString).deletingLastPathComponent
        }
        return path
    }
}
