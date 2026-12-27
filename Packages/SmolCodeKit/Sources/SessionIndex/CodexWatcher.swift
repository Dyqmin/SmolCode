import CoreServices
import Foundation
import ReadModel

/// Changes to Codex's transcripts and thread names, wherever Codex runs, and which threads are working. It only observes; it never
/// touches the files.
///
/// FSEvents reports a write when its file is closed, and Codex keeps a thread's file open for as long as it has the thread. So
/// FSEvents tells which files come and go, and each thread that is open now (it has a lock file) gets a watch on its file.
///
/// A thread is working when its latest turn is open and a live process has the thread. The process keeps the lock file open, and a
/// crash leaves the file. Whoever opens the thread next makes a new one, so a turn older than the lock file died with its process.
public final class CodexWatcher: @unchecked Sendable {
    /// Every working thread, each time that changes, and once after the start.
    public typealias WorkingHandler = @Sendable (Set<String>) -> Void
    /// The processes that have a file open. Slow, so it's asked once per lock file.
    public typealias Holders = @Sendable (URL) -> [Int32]

    private struct Lock: Equatable {
        var number: UInt64
        var made: Date
    }

    private struct OpenThread {
        var file: URL
        var lock: Lock
        var source: any DispatchSourceFileSystemObject
        var turn = CodexTurnTail()
        /// `codex exec`, a subagent or a reviewer: no Session, so never looked at further. Nil: not read yet.
        var isAutomated: Bool?
        /// An exit source for each process that has this lock. Empty: not asked yet, or nobody.
        var holders: [Int32: any DispatchSourceProcess] = [:]
        /// Counts the looks that found the turn ended.
        var ends = 0

        func cancel() {
            source.cancel()
            for holder in holders.values { holder.cancel() }
        }
    }

    private let home: CodexHome
    private let latency: TimeInterval
    /// How long an ended turn still counts: a goal's next one starts right after it.
    private let settle: TimeInterval
    private let handler: ProjectsWatcher.Handler
    private let holders: Holders
    private let workingChanged: WorkingHandler
    /// Everything below is used on this queue only.
    private let queue = DispatchQueue(label: "CodexWatcher", qos: .utility)
    private var watcher: ProjectsWatcher?
    private var open: [String: OpenThread] = [:]
    private var changed: Set<URL> = []
    private var working: Set<String> = []
    private var hasReported = false

    /// `latency` is how long writes are collected before they're reported together.
    public init(home: URL, latency: TimeInterval = 0.3, settle: TimeInterval = 1, holders: @escaping Holders = { _ in [] },
                working: @escaping WorkingHandler = { _ in }, handler: @escaping ProjectsWatcher.Handler) {
        self.home = CodexHome(home)
        self.latency = latency
        self.settle = settle
        self.holders = holders
        workingChanged = working
        self.handler = handler
    }

    deinit { for thread in open.values { thread.cancel() } }

    public func start() {
        queue.async { [self] in
            guard watcher == nil else { return }
            let watcher = ProjectsWatcher(roots: [home.folder, home.names, home.locks].compactMap { $0 }, latency: latency) { [weak self] urls in
                guard let self else { return }
                self.queue.async { self.filesChanged(urls) }
            }
            watcher.start()
            self.watcher = watcher
            watchOpenThreads()
            for thread in open.keys { update(thread) }
            hasReported = true
            workingChanged(working)
        }
    }

    private func filesChanged(_ urls: [URL]) {
        watchOpenThreads()
        let transcripts = urls.filter { $0.pathExtension == "jsonl" }
        if !transcripts.isEmpty { handler(transcripts) }
    }

    private func lock(at url: URL) -> Lock? {
        guard let values = try? FileManager.default.attributesOfItem(atPath: url.path), let made = values[.creationDate] as? Date,
              let number = values[.systemFileNumber] as? UInt64 else { return nil }
        return Lock(number: number, made: made)
    }

    /// One watch per open thread, on its latest file: a revert goes on in a new one.
    private func watchOpenThreads() {
        var locks: [String: Lock] = [:]
        for url in (try? FileManager.default.contentsOfDirectory(at: home.locks, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "lock" {
            locks[url.deletingPathExtension().lastPathComponent] = lock(at: url)
        }
        for (thread, watch) in open where locks[thread] == nil {
            watch.cancel()
            open[thread] = nil
            set(thread, working: false)
        }
        guard !locks.isEmpty else { return }
        for file in home.files() {
            guard let thread = CodexRollout.threadID(of: file), let lock = locks[thread] else { continue }
            if let known = open[thread], known.file == file {
                guard known.lock != lock else { continue }
                // Someone else has it now.
                for holder in known.holders.values { holder.cancel() }
                open[thread]?.lock = lock
                open[thread]?.holders = [:]
            } else {
                open[thread]?.cancel()
                open[thread] = watch(file).map { OpenThread(file: file, lock: lock, source: $0) }
            }
            note(file)  // what was written before the watch
        }
    }

    // MARK: Working

    /// Reads what the thread's file has new, and whether it's working then.
    private func update(_ thread: String) {
        guard var it = open[thread] else { return }
        it.turn.read(it.file)
        if it.isAutomated == nil { it.isAutomated = CodexRollout.read(it.file)?.isAutomated }
        open[thread] = it
        if isWorking(thread) { return set(thread, working: true) }
        guard working.contains(thread) else { return }
        // An ended turn: one look a moment later. A dead one is over now.
        if it.turn.openSince != nil { return set(thread, working: false) }
        let ends = it.ends + 1
        open[thread]?.ends = ends
        queue.asyncAfter(deadline: .now() + settle) { [weak self] in
            // A later look, or one about to come, decides instead.
            guard let self, let now = open[thread], now.ends == ends, now.turn.openSince == nil, !changed.contains(now.file) else { return }
            set(thread, working: false)
        }
    }

    private func isWorking(_ thread: String) -> Bool {
        // The file's times are cut to milliseconds.
        guard let it = open[thread], it.isAutomated != true, let since = it.turn.openSince, since > it.lock.made - 0.002 else { return false }
        if it.holders.isEmpty {
            for pid in holders(home.locks.appending(path: thread + ".lock")) { open[thread]?.holders[pid] = watchExit(of: pid, with: thread, it.lock) }
        }
        return open[thread]?.holders.isEmpty == false
    }

    /// An already dead process reports its exit at once.
    private func watchExit(of pid: Int32, with thread: String, _ lock: Lock) -> any DispatchSourceProcess {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self, open[thread]?.lock == lock, let holder = open[thread]?.holders.removeValue(forKey: pid) else { return }
            holder.cancel()
            update(thread)
        }
        source.resume()
        return source
    }

    private func set(_ thread: String, working isWorking: Bool) {
        guard working.contains(thread) != isWorking else { return }
        if isWorking { working.insert(thread) } else { working.remove(thread) }
        if hasReported { workingChanged(working) }
    }

    // MARK: Writes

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
            for url in urls {
                if let thread = CodexRollout.threadID(of: url), self.open[thread]?.file == url { self.update(thread) }
            }
            self.handler(urls)
        }
    }
}
