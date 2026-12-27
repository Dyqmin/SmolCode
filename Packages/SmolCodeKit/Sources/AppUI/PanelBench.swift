import AppKit

/// A debug benchmark of the panels' slides (`-panelBench N`, with `-frameLogPath FILE`, which logs every frame of a
/// slide). A few seconds after launch it opens and closes Files N times, then the side chat, then the sidebar, then maximizes Files N times, then
/// opens and closes the sidebar with Files maximized (`-panelBenchFile PATH`: that file open; `-panelBenchOnly YES`: only this part), from inside the app: pressing the buttons through accessibility keeps the main thread busy during the slide. `-panelBenchQuit YES`
/// quits after. `scripts/dev/perf slide` runs it.
@MainActor
enum PanelBench {
    private static var started = false

    static func startIfAsked(_ model: AppModel) {
        let count = UserDefaults.standard.integer(forKey: "panelBench")
        guard !started, count > 0 else { return }
        started = true
        Task {
            try? await Task.sleep(for: .seconds(6))
            let only = UserDefaults.standard.bool(forKey: "panelBenchOnly")
            for toggle in only ? [] : [model.toggleFilesPanel, model.sideChats.togglePanel, { model.toggles.sidebarVisible.toggle() }] {
                for _ in 0..<(count * 2) {
                    toggle()
                    try? await Task.sleep(for: .milliseconds(1200))
                }
            }
            model.showFilesPanel()
            try? await Task.sleep(for: .milliseconds(1200))
            for _ in 0..<(only ? 0 : count * 2) {
                model.toggles.sidePane.cover.toggle()
                try? await Task.sleep(for: .milliseconds(1200))
            }
            if let path = UserDefaults.standard.string(forKey: "panelBenchFile") { model.showFile(path) }
            try? await Task.sleep(for: .milliseconds(1200))
            model.toggles.sidePane.cover.toggle()
            try? await Task.sleep(for: .milliseconds(1200))
            for _ in 0..<(count * 2) {
                model.toggles.sidebarVisible.toggle()
                try? await Task.sleep(for: .milliseconds(1200))
            }
            // Not from the task: quitting waits for work on the main actor, which this would hold.
            if UserDefaults.standard.bool(forKey: "panelBenchQuit") { DispatchQueue.main.async { NSApp.terminate(nil) } }
        }
    }
}
