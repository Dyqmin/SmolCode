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
        guard stream == nil else { return }
        // Watch the nearest existing ancestor of each path, so folders created later are noticed.
        let stops = Set(([roots.claudeHome] + roots.repos).map { Self.realPath($0.path) })
        let watchRoots = Set(relevant.map { Self.nearestExisting($0, stoppingAt: stops) }).sorted()
        guard !watchRoots.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                           | kFSEventStreamCreateFlagNoDefer)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<CommandDiscoveryWatcher>.fromOpaque(info).takeUnretainedValue()
            let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            if array.prefix(count).contains(where: watcher.isRelevant) {
                watcher.handler(CommandDiscovery.discover(watcher.roots))
            }
        }
        guard let s = FSEventStreamCreate(
            nil, callback, &context, watchRoots as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, FSEventStreamCreateFlags(flags))
        else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
    }

    public func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    /// Inside a watched path, or an ancestor of one (a folder on the way being created or renamed).
    func isRelevant(_ path: String) -> Bool {
        let path = path.hasSuffix("/") ? String(path.dropLast()) : path
        return relevant.contains { path == $0 || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }
    }

    static func nearestExisting(_ path: String, stoppingAt stops: Set<String>) -> String {
        var current = path
        while !FileManager.default.fileExists(atPath: current) && !stops.contains(current) && current != "/" {
            current = (current as NSString).deletingLastPathComponent
        }
        return current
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
