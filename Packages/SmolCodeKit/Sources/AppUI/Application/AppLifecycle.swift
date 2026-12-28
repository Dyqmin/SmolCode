import AppKit
import Foundation
import Layouts

/// Holds quitting until running `claude` processes are stopped, at most `limit` (process-lifecycle.md,
/// "Shutdown"). Anything still alive after that is found by the reaper on the next launch.
@MainActor
public final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    public static let limit: Duration = .seconds(4)

    /// Created with the App, before any window or setting is read: carry data over from an earlier
    /// identity first (ADR 0080). The fonts warm up meanwhile, off the main thread (ADR 0166), and so does date
    /// formatting: the first format loads ICU's date patterns (~10 ms), which the sidebar rows' tooltips need for the
    /// window's first frame (ADR 0167).
    override public init() {
        // Thin scroll bars that show while scrolling, also with a mouse connected, when macOS would otherwise show wide
        // ones all the time in every panel. A registered default: System Settings' own choice ("Always") still wins.
        UserDefaults.standard.register(defaults: ["AppleShowScrollBars": "WhenScrolling"])
        BundledFonts.warmUp()
        DispatchQueue.global(qos: .userInitiated).async { _ = Date.now.formatted(date: .abbreviated, time: .shortened) }
        LegacyIdentityMigration.runAtLaunch()
        super.init()
    }

    /// Starts the updater (ADR 0127) once the app is up; it checks only if the user allowed it.
    public func applicationDidFinishLaunching(_ notification: Notification) {
        _ = AppUpdater.shared
    }

    /// Quits from code that runs on the main queue. `terminate` called right there never returns: it waits for the answer below, whose
    /// task needs the main queue, which is still busy with the caller. From the run loop the queue is free, as with ⌘Q.
    static func quit() {
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = AppModel.current else { return .terminateNow }
        Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await model.prepareToQuit() }
                group.addTask { try? await Task.sleep(for: Self.limit) }
                await group.next()
                group.cancelAll()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
