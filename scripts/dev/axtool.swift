import ApplicationServices
import Foundation
// usage: axtool <pid> find <substring> [nth]          — print matching elements (role, text, actions)
//        axtool <pid> do <substring> <action> [nth]   — perform an action (AXPress, AXShowMenu, or a custom action's name)
//        axtool <pid> focus <substring> [nth]         — set AXFocused
let a = CommandLine.arguments
let app = AXUIElementCreateApplication(pid_t(a[1])!)
let cmd = a[2]; var want = a[3]
func attr(_ e: AXUIElement, _ n: String) -> String? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success, let v else { return nil }
    if let s = v as? String { return s }
    if let n = v as? NSNumber { return n.stringValue }
    return nil
}
func children(_ e: AXUIElement) -> [AXUIElement] {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
    return (v as? [AXUIElement]) ?? []
}
func actions(_ e: AXUIElement) -> [String] {
    var names: CFArray?
    AXUIElementCopyActionNames(e, &names)
    return (names as? [String]) ?? []
}
var hits: [(AXUIElement, String)] = []
func walk(_ e: AXUIElement, _ d: Int) {
    guard d < 60 else { return }
    let text = ["AXRole", "AXDescription", "AXTitle", "AXHelp", "AXValue", "AXIdentifier", "AXPlaceholderValue"].compactMap { attr(e, $0) }.joined(separator: " | ")
    if text.contains(want) { hits.append((e, text)) }
    if attr(e, "AXRole") == "AXTable" || attr(e, "AXRole") == "AXOutline" {
        var v: CFTypeRef?
        if AXUIElementCopyAttributeValue(e, "AXVisibleRows" as CFString, &v) == .success, let rows = v as? [AXUIElement] {
            for r in rows { walk(r, d + 1) }
            return
        }
    }
    for c in children(e) { walk(c, d + 1) }
}
walk(app, 0)
let extra = (cmd == "do" || cmd == "scroll") ? 5 : (cmd == "sweep" ? 99 : 4)
let nth = Int(a.count > extra ? a[extra] : "0") ?? 0
switch cmd {
case "find":
    for (e, t) in hits.prefix(20) { print(t.prefix(160).replacingOccurrences(of: "\n", with: "⏎"), "||", actions(e).joined(separator: ", ")) }
    if hits.isEmpty { print("not found") }
case "do":
    guard hits.count > nth else { print("not found"); exit(1) }
    let e = hits[nth].0
    let name = actions(e).first { $0 == a[4] || $0.contains("Name:\(a[4])") } ?? a[4]
    print(AXUIElementPerformAction(e, name as CFString) == .success ? "did \(a[4])" : "failed \(a[4]) (has: \(actions(e)))")
case "focus":
    guard hits.count > nth else { print("not found"); exit(1) }
    print(AXUIElementSetAttributeValue(hits[nth].0, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success ? "focused" : "failed")
case "select":
    // axtool <pid> select <substring of the element's value> <phrase to select>
    guard let (e, _) = hits.first, let value = attr(e, "AXValue"), let r = value.range(of: a[4]) else { print("not found"); exit(1) }
    var range = CFRange(location: value.utf16.distance(from: value.startIndex, to: r.lowerBound), length: a[4].utf16.count)
    let v = AXValueCreate(.cfRange, &range)!
    print(AXUIElementSetAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, v) == .success ? "selected" : "failed")
case "scroll":
    // axtool <pid> scroll <substring identifying the scroll bar's area> <0...1> [nth]
    guard hits.count > nth else { print("not found"); exit(1) }
    var bar: AXUIElement? = nil
    for c in children(hits[nth].0) where attr(c, "AXRole") == "AXScrollBar" && attr(c, "AXOrientation") == "AXVerticalOrientation" { bar = c }
    guard let bar else { print("no bar"); exit(1) }
    print(AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: Double(a[4])!)) == .success ? "scrolled" : "failed")
case "sweep":
    // axtool <pid> sweep <nth scroll area> <steps> <delay ms> [text of a button to press when it shows]
    let area = hits[Int(a[4])!].0
    var bar: AXUIElement? = nil
    for c in children(area) where attr(c, "AXRole") == "AXScrollBar" && attr(c, "AXOrientation") == "AXVerticalOrientation" { bar = c }
    let steps = Int(a[5])!, delay = UInt32(a[6])! * 1000
    let press = a.count > 7 ? a[7] : nil
    for i in 0...steps {
        AXUIElementSetAttributeValue(bar!, kAXValueAttribute as CFString, NSNumber(value: Double(i) / Double(steps)))
        usleep(delay)
        if let press {
            hits = []
            want = press
            walk(area, 0)
            if let (e, t) = hits.first(where: { $0.1.contains(press) && actions($0.0).contains("AXPress") }) {
                AXUIElementPerformAction(e, "AXPress" as CFString); print("pressed", t.prefix(40), "at", i)
            }
        }
    }
    print("swept")
default: break
}
