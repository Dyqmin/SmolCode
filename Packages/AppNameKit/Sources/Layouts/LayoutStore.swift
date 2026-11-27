import AppCore
import CoreServices
import Foundation

/// Holds the active Layout: the user's file if it decodes, else the bundled default. Watches the user
/// Layouts folder and hot-reloads. A bad file never blanks the window: it falls back to the default and the
/// error goes to the debug view.
@MainActor @Observable
public final class LayoutStore {
    /// The user Layout that overrides the default (`<Application Support>/<app>/Layouts/layout.json`).
    public static let userFileName = "layout.json"

    public private(set) var layout: LayoutFile = .bundledDefault
    /// Why the user file isn't in use, if it exists but can't be used.
    public private(set) var lastError: LayoutFile.LoadError?
    /// Where the active Layout came from.
    public private(set) var source: Source = .bundled
    public private(set) var reloadCount = 0

    public enum Source: Equatable, Sendable { case bundled, user(URL) }

    public let folder: URL
    @ObservationIgnored private var watcher: FolderWatcher?

    public init(folder: URL) {
        self.folder = folder
        reload()
    }

    public static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: AppIdentity.supportFolderName).appending(path: "Layouts")
    }

    public var userFile: URL { folder.appending(path: Self.userFileName) }

    public func reload() {
        reloadCount += 1
        guard let data = try? Data(contentsOf: userFile) else {
            lastError = nil
            setLayout(.bundledDefault, source: .bundled)
            return
        }
        switch LayoutFile.decode(data) {
        case .success(let file):
            lastError = nil
            setLayout(file, source: .user(userFile))
        case .failure(let error):
            lastError = error
            setLayout(.bundledDefault, source: .bundled)
        }
    }

    private func setLayout(_ file: LayoutFile, source: Source) {
        if layout != file { layout = file }
        if self.source != source { self.source = source }
    }

    /// Starts hot reload. Creating the folder is ours to do (it's under Application Support, not ~/.claude).
    public func startWatching() {
        guard watcher == nil else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        watcher = FolderWatcher(folder: folder) { [weak self] in
            Task { @MainActor in self?.reload() }
        }
    }

    public func stopWatching() { watcher = nil }
}

/// FSEvents on one folder (file-level, coalesced). Any change calls `onChange`.
final class FolderWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "FolderWatcher", qos: .utility)

    init(folder: URL, latency: TimeInterval = 0.2, onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().onChange()
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, callback, &context, [folder.resolvingSymlinksInPath().path] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                                          FSEventStreamCreateFlags(flags)) else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
    }

    deinit {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
    }
}
