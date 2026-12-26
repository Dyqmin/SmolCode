import CoreServices
import Foundation

/// Re-runs a harness's discovery when the command, skill or plugin folders change. FSEvents coalesces events
/// over `latency`; events outside those folders (transcripts, `.claude/worktrees`, settings) are ignored.
/// It only observes and reads; it never writes.
public final class CommandDiscoveryWatcher: @unchecked Sendable {
    public typealias Handler = @Sendable ([CommandEntry]) -> Void

    public let roots: any CommandRoots
    private let latency: TimeInterval
    private let handler: Handler
    private let queue = DispatchQueue(label: "CommandDiscoveryWatcher", qos: .utility)
    private static let onQueue = DispatchSpecificKey<ObjectIdentifier>()
    private var stream: FSEventStreamRef?
    /// Real paths of the watched folders/files, for filtering events.
    private let relevant: [String]

    /// What a callback needs. The stream keeps it, so one still running when the watcher goes uses nothing that's gone.
    private final class Callback: Sendable {
        let relevant: [String], roots: any CommandRoots, handler: Handler
        init(_ relevant: [String], _ roots: any CommandRoots, _ handler: @escaping Handler) {
            (self.relevant, self.roots, self.handler) = (relevant, roots, handler)
        }
    }

    /// `handler` runs on a background queue with the fresh discovery result after each relevant change.
    public init(roots: any CommandRoots, latency: TimeInterval = 0.5, handler: @escaping Handler) {
        self.roots = roots
        self.latency = latency
        self.handler = handler
        queue.setSpecific(key: Self.onQueue, value: ObjectIdentifier(queue))
        self.relevant = roots.watchedPaths.map { Self.realPath($0.path) }
    }

    deinit { stop() }

    public func start() {
        guard stream == nil, !relevant.isEmpty else { return }

        let own = Unmanaged.passRetained(Callback(relevant, roots, handler))
        defer { own.release() }  // the stream has retained it by then
        var context = FSEventStreamContext(
            version: 0, info: own.toOpaque(),
            retain: { info in info.map { UnsafeRawPointer(Unmanaged<Callback>.fromOpaque($0).retain().toOpaque()) } },
            release: { info in if let info { Unmanaged<Callback>.fromOpaque(info).release() } }, copyDescription: nil)
        // The paths themselves, existing or not: FSEvents reports one that appears later, and nothing around it, so
        // a build in a repo without `.claude` costs nothing (an ancestor watch got all of it). `WatchRoot` adds a
        // folder on the way being renamed (`.claude` moved away).
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                           | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watched = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
            let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            if array.prefix(count).contains(where: { CommandDiscoveryWatcher.isRelevant($0, to: watched.relevant) }) {
                watched.handler(watched.roots.discover())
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

    /// Inside a watched path, or an ancestor of one (a folder on the way being created or renamed).
    func isRelevant(_ path: String) -> Bool { Self.isRelevant(path, to: relevant) }

    private static func isRelevant(_ path: String, to relevant: [String]) -> Bool {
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
