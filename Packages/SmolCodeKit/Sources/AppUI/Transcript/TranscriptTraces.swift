import AppKit
import Layouts

/// A debug trace of the transcript's scroll position (`-scrollTracePath FILE`): one line per table update and per
/// scroll, to find jumps by numbers (where the end is, where the last prompt sits on screen) instead of by eye.
enum ScrollTrace {
    nonisolated(unsafe) private static let handle: FileHandle? = {
        guard let path = UserDefaults.standard.string(forKey: "scrollTracePath") else { return nil }
        FileManager.default.createFile(atPath: path, contents: nil)
        let handle = FileHandle(forWritingAtPath: path)
        handle?.seekToEndOfFile()
        return handle
    }()
    private static let start = Date()

    static var isOn: Bool { handle != nil }

    static func write(event: String, rows: Int, tail: [String], docHeight: CGFloat, clipY: CGFloat, gapBelowEnd: CGFloat,
                      lastPrompt: Int?, lastPromptY: CGFloat?, top: Int, topY: CGFloat) {
        guard let handle else { return }
        let t = Date().timeIntervalSince(start)
        let line = String(format: "%.3f %@ rows=%d tail=%@ doc=%.1f clipY=%.1f gap=%.1f prompt=%d promptY=%@ top=%d topY=%.1f\n", t, event, rows,
                          tail.joined(separator: ","), docHeight, clipY, gapBelowEnd, lastPrompt ?? -1,
                          lastPromptY.map { String(format: "%.1f", $0) } ?? "-", top, topY)
        handle.write(Data(line.utf8))
    }
}

/// A debug log of frame timing (`-frameLogPath FILE`): one line per second with the frames the display
/// link got, how many vsyncs were missed (the main thread was busy past a frame's deadline: what shows as a stutter
/// while scrolling) and the longest gap. Each panel slide or resize drag adds a line with every frame's gap in ms.
/// Measured inside the app, so it needs no system-wide tracing.
@MainActor
final class FrameLog: NSObject {
    private let handle: FileHandle
    private weak var view: NSView?
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0, secondStart: CFTimeInterval = 0
    private var frames = 0, missed = 0, longest: CFTimeInterval = 0
    private var panelGaps: [Double] = []

    init?(view: NSView) {
        guard let path = UserDefaults.standard.string(forKey: "frameLogPath") else { return nil }
        FileManager.default.createFile(atPath: path, contents: nil)
        guard let handle = FileHandle(forWritingAtPath: path) else { return nil }
        self.handle = handle
        self.view = view
        super.init()
        // The screen's, not the view's: that one stops while the transcript is hidden under a maximized pane.
        guard let link = NSScreen.main?.displayLink(target: self, selector: #selector(tick)) else { return nil }
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard view?.window != nil || last == 0 else { link.invalidate(); return }
        let now = link.timestamp, frame = max(link.targetTimestamp - link.timestamp, 1.0 / 240)
        if last > 0 {
            let gap = now - last
            frames += 1
            missed += max(Int((gap / frame).rounded()) - 1, 0)
            longest = max(longest, gap)
            if PanelDrag.isActive {
                panelGaps.append(gap * 1000)
            } else if !panelGaps.isEmpty {
                panelGaps.append(gap * 1000)  // the frame after: what waited for the end
                handle.write(Data(("panel " + panelGaps.map { String(format: "%.0f", $0) }.joined(separator: " ") + "\n").utf8))
                panelGaps = []
            }
        } else {
            secondStart = now
        }
        last = now
        guard now - secondStart >= 1 else { return }
        let line = String(format: "wall=%.3f frames=%d missed=%d longest_ms=%.1f hz=%.0f\n",
                          Date().timeIntervalSince1970, frames, missed, longest * 1000, 1 / frame)
        handle.write(Data(line.utf8))
        secondStart = now; frames = 0; missed = 0; longest = 0
    }
}
