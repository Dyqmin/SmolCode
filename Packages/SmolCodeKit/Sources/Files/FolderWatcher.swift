import CoreServices
import Foundation

/// FSEvents on a folder while the Files panel is open (ADR 0112): folder-level events, coalesced over `latency`
/// seconds, delivered as the changed folders. It only observes.
public final class FolderWatcher: @unchecked Sendable {
    public typealias Handler = @Sendable ([URL]) -> Void

    private let folder: URL
    private let latency: TimeInterval
    private let handler: Handler
    private let queue = DispatchQueue(label: "FolderWatcher", qos: .utility)
    private var stream: FSEventStreamRef?

    public init(folder: URL, latency: TimeInterval = 1, handler: @escaping Handler) {
        self.folder = folder
        self.latency = latency
        self.handler = handler
    }

    deinit { stop() }

    public func start() {
        guard stream == nil else { return }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            let urls = Set(array.prefix(count)).map { URL(fileURLWithPath: $0) }
            if !urls.isEmpty { watcher.handler(urls) }
        }
        guard let s = FSEventStreamCreate(nil, callback, &context, [folder.path] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                                          FSEventStreamCreateFlags(flags))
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
