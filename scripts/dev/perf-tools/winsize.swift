import ApplicationServices
import Foundation
// winsize <pid> get | set <width>                       set the main window's width (AXSize; not a live resize)
// winsize <pid> wobble <steps> <delay ms> <delta pt> narrow the main window by up to delta and back, twice
let a = CommandLine.arguments
let app = AXUIElementCreateApplication(pid_t(a[1])!)
var v: CFTypeRef?
AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v)
let wins = (v as? [AXUIElement]) ?? []
func size(_ w: AXUIElement) -> CGSize {
    var s: CFTypeRef?; var sz = CGSize.zero
    AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &s)
    if let s { AXValueGetValue(s as! AXValue, .cgSize, &sz) }
    return sz
}
func set(_ w: AXUIElement, _ s: CGSize) { var s = s; AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!) }
guard let win = wins.max(by: { size($0).width < size($1).width }) else { print("no window"); exit(1) }
let start = size(win)
switch a[2] {
case "get":
    print(Int(start.width))
case "set":
    set(win, CGSize(width: Double(a[3])!, height: start.height))
case "wobble":
    let steps = Int(a[3])!, delay = UInt32(a[4])! * 1000, delta = Double(a[5])!
    let t0 = Date()
    for i in 0...steps {
        let phase = Double(i) / Double(steps) * 4 * .pi
        set(win, CGSize(width: start.width - delta * (1 - cos(phase)) / 2, height: start.height))
        usleep(delay)
    }
    set(win, start)
    print("resized \(steps) steps in \(String(format: "%.2f", Date().timeIntervalSince(t0))) s from \(start)")
default:
    print("usage: winsize <pid> set <width> | wobble <steps> <delay ms> <delta pt>"); exit(1)
}
