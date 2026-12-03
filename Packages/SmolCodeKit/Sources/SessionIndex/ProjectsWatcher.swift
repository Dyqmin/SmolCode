import CoreServices
import Foundation

/// FSEvents on the Accounts' `projects` folders (`~/.claude/projects` for the Default Account): file-level events, coalesced. Covers Sessions run by our Runners and
/// by plain terminals alike (read-model.md, "Live tail"). It only observes; it never touches the files.
public final class ProjectsWatcher: @unchecked Sendable {
    public typealias Handler = @Sendable ([URL]) -> Void

    private let roots: [URL]
    private let latency: TimeInterval
    private let handler: Handler
    private let queue = DispatchQueue(label: "ProjectsWatcher", qos: .utility)
    private var stream: FSEventStreamRef?

    /// `latency` is FSEvents' coalescing window in seconds.
    public convenience init(root: URL, latency: TimeInterval = 0.3, handler: @escaping Handler) {
        self.init(roots: [root], latency: latency, handler: handler)
    }

    /// One stream over several folders. A folder that doesn't exist yet is watched from when it appears.
    public init(roots: [URL], latency: TimeInterval = 0.3, handler: @escaping Handler) {
        self.roots = roots
        self.latency = latency
        self.handler = handler
    }

    deinit { stop() }

    public func start() {
        guard stream == nil, !roots.isEmpty else { return }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                           | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<ProjectsWatcher>.fromOpaque(info).takeUnretainedValue()
            let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            var unique = Set<String>()
            let urls = array.prefix(count).compactMap { unique.insert($0).inserted ? URL(fileURLWithPath: $0) : nil }
            if !urls.isEmpty { watcher.handler(urls) }
        }
        guard let s = FSEventStreamCreate(
            nil, callback, &context, roots.map(\.path) as CFArray,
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
}
