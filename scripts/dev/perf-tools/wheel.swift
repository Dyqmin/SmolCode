// wheel PID SECONDS SPEED up|down : scrolls the app's window as a trackpad does, SPEED points a second in 120 events a second sent through
// the window server, with the pointer over the window's middle (put back after). Sends nothing unless PID is the front app and the window
// under the pointer is its own, and stops when that ends. Prints when it began and ended (seconds since 1970).
import AppKit

let args = CommandLine.arguments
guard args.count == 5, let pid = Int32(args[1]), let seconds = Double(args[2]), let speed = Double(args[3]) else { print("usage: wheel PID SECONDS SPEED up|down"); exit(1) }
guard CGPreflightPostEventAccess() else { print("the terminal may not send events (System Settings, Privacy & Security, Accessibility)"); exit(1) }

/// The normal windows on screen, front to back.
func windows() -> [(pid: Int32, frame: CGRect)] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.filter { $0[kCGWindowLayer as String] as? Int == 0 }.compactMap { w in
        guard let pid = w[kCGWindowOwnerPID as String] as? Int32, let bounds = w[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
        return (pid, frame)
    }
}
func isOurs() -> Bool {
    guard let at = CGEvent(source: nil)?.location else { return false }
    let all = windows()  // NSWorkspace learns which app is in front through a run loop, which this doesn't have
    return all.first?.pid == pid && all.first { $0.frame.contains(at) }?.pid == pid
}

guard let window = windows().filter({ $0.pid == pid }).max(by: { $0.frame.width < $1.frame.width }), let before = CGEvent(source: nil)?.location else { print("no window"); exit(1) }
CGWarpMouseCursorPosition(CGPoint(x: window.frame.midX, y: window.frame.midY))
defer { CGWarpMouseCursorPosition(before) }
usleep(300_000)

let events = Int(seconds * 120), began = Date().timeIntervalSince1970
var rest = 0.0
for i in 0..<events {
    if i % 30 == 0, !isOurs() { print("stopped: another app is in front or under the pointer"); break }
    rest += speed / 120
    let points = rest.rounded(.down)
    rest -= points
    guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(points) * (args[4] == "up" ? 1 : -1), wheel2: 0, wheel3: 0) else { break }
    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: i == 0 ? 1 : i == events - 1 ? 4 : 2)  // began, ended, changed
    event.post(tap: .cghidEventTap)
    let next = began + Double(i + 1) / 120 - Date().timeIntervalSince1970
    if next > 0 { usleep(UInt32(next * 1_000_000)) }
}
print(began, Date().timeIntervalSince1970)
