import AppKit
import Layouts
import SwiftUI

/// The newest characters of a streaming reply, paced and fading in on the theme's spring (ADR 0138). Each change's
/// new characters are cut into groups of `groupSize` (bigger for a burst), and each group gets a start: spread over the time the text
/// takes to arrive (the rate measured as it goes), never more than `maxLag` behind it. From its start a group goes
/// from clear to full ink along the spring's step response, up to its first crossing (`duration`). The text view
/// masks the groups (`ReplyFadeMask`); Core Animation runs the fades.
final class ReplyFade {
    /// A first text this short fades in; longer, it's a reply shown again (scrolled back into view), drawn at once.
    static let freshLimit = 64
    /// Characters per mask layer.
    static let groupSize = 3
    /// The most groups one change adds: a burst (thousands of characters after a tool call) gets bigger groups,
    /// not hundreds of layers at once.
    static let maxGroupsPerChange = 15
    /// The most a change's last group starts after the change, and the most a change waits for the one before.
    static let maxLag = 0.2
    /// Added to the catch-up speed, so a change is never spread thin.
    static let minRate = 60.0
    /// How quickly the measured rate follows a change, in seconds.
    static let smoothing = 0.4

    struct Group: Equatable { var location: Int; var begin: CFTimeInterval }
    /// Where each group's characters start, and when it starts to fade in; ascending.
    private(set) var groups: [Group] = []
    let token: SpringToken
    let duration: CFTimeInterval
    private var rate = 0.0
    private var lastArrival: CFTimeInterval?
    private var nextFree: CFTimeInterval = 0

    init(spring token: SpringToken) {
        self.token = token
        duration = Self.duration(of: Spring(mass: token.mass, stiffness: token.stiffness, damping: token.damping))
    }

    private init(copying other: ReplyFade) {
        token = other.token
        duration = other.duration
        groups = other.groups
        rate = other.rate
        lastArrival = other.lastArrival
        nextFree = other.nextFree
    }

    func copy() -> ReplyFade { ReplyFade(copying: self) }

    /// The time the spring first reaches its target (or settles, without overshoot).
    private static func duration(of spring: Spring) -> CFTimeInterval {
        let limit = min(spring.settlingDuration, 2)
        var t = 0.0
        while t < limit {
            if spring.value(target: 1.0, time: t) >= 0.995 { return t }
            t += 1.0 / 240
        }
        return limit
    }

    /// The fade of a group starting at `begin` (host time), on the spring; clear before it starts.
    func animation(from begin: CFTimeInterval) -> CAAnimation {
        let a = CASpringAnimation(keyPath: "opacity")
        a.mass = token.mass
        a.stiffness = token.stiffness
        a.damping = token.damping
        a.fromValue = 0
        a.toValue = 1
        a.duration = duration
        a.beginTime = begin
        a.fillMode = .backwards
        return a
    }

    /// The text went from `old` to `new` characters: what's past `old` is new.
    func grew(from old: Int, to new: Int, at t: CFTimeInterval) {
        groups.removeAll { $0.location >= min(old, new) }
        guard new > old else { return }
        let added = new - old
        if let last = lastArrival {
            let interval = max(t - last, 0.001)
            // Chunks landing together (a burst) barely move the rate; a pause sets it to the new pace.
            let instant = min(Double(added) / interval, 5000)
            rate = rate == 0 ? instant : rate + (instant - rate) * min(1, interval / Self.smoothing)
        }
        lastArrival = t
        let start = max(t, min(nextFree, t + Self.maxLag))
        let span = Double(added) / max(rate, Double(added) / Self.maxLag + Self.minRate)
        let size = max(Self.groupSize, (added + Self.maxGroupsPerChange - 1) / Self.maxGroupsPerChange)
        for k in stride(from: 0, to: added, by: size) {
            groups.append(Group(location: old + k, begin: start + span * Double(k) / Double(added)))
        }
        nextFree = start + span
    }

    /// When the last character is at full ink.
    var end: CFTimeInterval { (groups.last?.begin ?? 0) + duration }

    /// Where the characters still fading start, dropping groups that are done.
    func fadingStart(at now: CFTimeInterval) -> Int? {
        if let done = groups.lastIndex(where: { now - $0.begin >= duration }) { groups.removeFirst(done + 1) }
        return groups.first?.location
    }

    /// The characters of the `i`th group in a text of `length`.
    func range(of i: Int, length: Int) -> NSRange {
        let lo = min(groups[i].location, length)
        let hi = min(i + 1 < groups.count ? groups[i + 1].location : length, length)
        return NSRange(location: lo, length: max(0, hi - lo))
    }
}

/// A streaming reply's fade, for the view that draws its text next: the JSONL row that replaces the in-flight
/// row, or the in-flight row's view made again. Without it the end of the reply popped to full ink at the swap.
@MainActor
enum ReplyFadeHandoff {
    private struct Entry { var text: NSAttributedString; var fade: ReplyFade; var time: CFTimeInterval }
    private static var entries: [ObjectIdentifier: Entry] = [:]
    /// How long after its last change a streaming view's fade can be taken over.
    static let window: CFTimeInterval = 0.5

    static func note(_ view: ObjectIdentifier, text: NSAttributedString, fade: ReplyFade, at now: CFTimeInterval) {
        prune(now)
        entries[view] = Entry(text: text, fade: fade, time: now)
    }

    /// A copy of the newest fade whose text `text` starts with, and that text's length.
    static func take(continuing text: NSAttributedString, at now: CFTimeInterval) -> (ReplyFade, Int)? {
        prune(now)
        guard !entries.isEmpty else { return nil }
        let string = text.string as NSString
        let match = entries.values.filter { $0.text.length > 0 && string.hasPrefix($0.text.string) }.max { $0.time < $1.time }
        return match.map { ($0.fade.copy(), $0.text.length) }
    }

    private static func prune(_ now: CFTimeInterval) {
        entries = entries.filter { now - $0.value.time < window }
    }

    static func reset() { entries = [:] }
}
