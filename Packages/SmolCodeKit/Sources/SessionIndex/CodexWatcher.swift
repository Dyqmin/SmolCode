import CoreServices
import Foundation
import ReadModel

/// Changes to Codex's transcripts and thread names, wherever Codex runs. It only observes; it never touches the files.
///
/// FSEvents reports a write when its file is closed, and Codex keeps a thread's file open for as long as it has the thread. So
/// FSEvents tells which files come and go, and each thread that is open now (it has a lock file) gets a watch on its file.
public final class CodexWatcher: @unchecked Sendable {
    private let home: CodexHome
    private let latency: TimeInterval
    private let handler: ProjectsWatcher.Handler
    /// Everything below is used on this queue only.
    private let queue = DispatchQueue(label: "CodexWatcher", qos: .utility)
    private var watcher: ProjectsWatcher?
    private var open: [String: (file: URL, source: any DispatchSourceFileSystemObject)] = [:]
    private var changed: Set<URL> = []

    /// `latency` is how long writes are collected before they're reported together.
    public init(home: URL, latency: TimeInterval = 0.3, handler: @escaping ProjectsWatcher.Handler) {
        self.home = CodexHome(home)
        self.latency = latency
        self.handler = handler
    }

    deinit { for (_, watch) in open { watch.source.cancel() } }

    public func start() {
        queue.async { [self] in
            guard watcher == nil else { return }
            let watcher = ProjectsWatcher(roots: [home.sessions, home.names, home.locks], latency: latency) { [weak self] urls in
                guard let self else { return }
                self.queue.async { self.filesChanged(urls) }
            }
            watcher.start()
            self.watcher = watcher
            watchOpenThreads()
        }
    }

    private func filesChanged(_ urls: [URL]) {
        watchOpenThreads()
        let transcripts = urls.filter { $0.pathExtension == "jsonl" }
        if !transcripts.isEmpty { handler(transcripts) }
    }

    /// One watch per open thread, on its latest file: a revert goes on in a new one.
    private func watchOpenThreads() {
        let locks = (try? FileManager.default.contentsOfDirectory(at: home.locks, includingPropertiesForKeys: nil)) ?? []
        let threads = Set(locks.filter { $0.pathExtension == "lock" }.map { $0.deletingPathExtension().lastPathComponent })
        for (thread, watch) in open where !threads.contains(thread) {
            watch.source.cancel()
            open[thread] = nil
        }
        guard !threads.isEmpty else { return }
        for file in home.currentFiles() {
            guard let thread = CodexRollout.threadID(of: file), threads.contains(thread), open[thread]?.file != file else { continue }
            open[thread]?.source.cancel()
            open[thread] = watch(file).map { (file, $0) }
            note(file)  // what was written before the watch
        }
    }

    private func watch(_ file: URL) -> (any DispatchSourceFileSystemObject)? {
        let descriptor = Darwin.open(file.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend], queue: queue)
        source.setEventHandler { [weak self] in self?.note(file) }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    private func note(_ file: URL) {
        changed.insert(file)
        guard changed.count == 1 else { return }
        queue.asyncAfter(deadline: .now() + latency) { [weak self] in
            guard let self else { return }
            let urls = Array(self.changed)
            self.changed = []
            self.handler(urls)
        }
    }
}
