import AppKit
import Layouts

/// The newest characters fade in under a mask on the reply text view's layer (ADR 0138): an opaque part over the settled text, and one
/// layer per group of characters whose opacity Core Animation springs from 0 to 1, starting when the group is
/// due (`ReplyFade` paces the starts). The app does no work per frame; it moves the mask's rects when the text
/// changes or wraps differently.
@MainActor
final class ReplyFadeMask {
    private var fade: ReplyFade?
    private var fadeMask: CALayer?
    private let settledMask = CALayer()
    /// The layer of each fading group, by its first character, with the start it was made for.
    private var groupMasks: [Int: (begin: CFTimeInterval, layer: CALayer)] = [:]
    private var fadeDone: DispatchWorkItem?

    /// The text went from `old` to `new` characters. A streaming reply fades in what it gained; a reply drawn
    /// for the first time takes over the fade of the streaming text it continues (the in-flight row it replaces,
    /// or this row's own view before it was made again), and fades in only what that didn't have.
    func textChanged(from old: Int, to new: Int, first: Bool, streams: Bool, animates: Bool, spring: SpringToken,
                     text: NSAttributedString, in view: ReplyNSTextView) {
        guard animates else {
            fade = nil
            update(in: view)
            return
        }
        let now = CACurrentMediaTime()
        if first {
            if let (taken, length) = ReplyFadeHandoff.take(continuing: text, at: now) {
                fade = taken
                taken.grew(from: length, to: new, at: now)
            } else if streams, new <= ReplyFade.freshLimit {
                fade = ReplyFade(spring: spring)
                fade?.grew(from: 0, to: new, at: now)
            } else {
                fade = nil
            }
        } else if streams {
            if fade == nil { fade = ReplyFade(spring: spring) }
            fade?.grew(from: old, to: new, at: now)
        } else {
            fade?.grew(from: min(old, new), to: new, at: now)
        }
        if streams, let fade { ReplyFadeHandoff.note(ObjectIdentifier(view), text: text, fade: fade, at: now) }
        update(in: view)
    }

    /// Another row is shown: nothing of this one's fade stays.
    func end(in view: ReplyNSTextView) {
        fade = nil
        clear(in: view)
    }

    /// The view's size or its text's wrapping changed.
    func laidOut(in view: ReplyNSTextView) {
        if fade != nil { update(in: view) }
    }

    private func clear(in view: ReplyNSTextView) {
        guard fadeMask != nil else { return }
        view.layer?.mask = nil
        fadeMask = nil
        groupMasks = [:]
        settledMask.sublayers = nil
        fadeDone?.cancel()
        fadeDone = nil
    }

    /// Puts the mask's rects where the fading characters are now laid out.
    private func update(in view: ReplyNSTextView) {
        let now = CACurrentMediaTime()
        guard let fade, let start = fade.fadingStart(at: now), let layer = view.layer, let layout = view.replyLayout,
              let container = view.textContainer, let length = view.textStorage?.length, start < length, view.bounds.width > 0 else {
            clear(in: view)
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let mask = fadeMask ?? {
            let m = CALayer()
            m.addSublayer(settledMask)
            layer.mask = m
            fadeMask = m
            return m
        }()
        mask.frame = layer.bounds
        mask.isGeometryFlipped = view.isFlipped != layer.isGeometryFlipped
        settledMask.frame = mask.bounds

        layout.ensureLayout(for: container)
        let origin = view.textContainerOrigin
        let width = view.bounds.width
        // Settled: everything above the first fading character's line, that line up to it, and below the text.
        let startGlyph = layout.glyphIndexForCharacter(at: start)
        let firstLine = layout.lineFragmentRect(forGlyphAt: startGlyph, effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
        let startX = firstLine.minX + layout.location(forGlyphAt: startGlyph).x
        let lastLine = layout.lineFragmentRect(forGlyphAt: max(0, layout.numberOfGlyphs - 1), effectiveRange: nil)
            .offsetBy(dx: origin.x, dy: origin.y)
        let bottom = max(lastLine.maxY, layout.extraLineFragmentRect.maxY + origin.y)
        Self.setRects(settledMask, [
            NSRect(x: 0, y: 0, width: width, height: firstLine.minY),
            NSRect(x: 0, y: firstLine.minY, width: startX, height: firstLine.height),
            NSRect(x: 0, y: bottom, width: width, height: max(0, view.bounds.height - bottom)),
        ])

        // Each group's part of each line it's on; a group starting a line takes the gutter (list markers, quote
        // bars, card edges), and the line's last part runs to the edge, so cards fade in with their text.
        var live = Set<Int>()
        for (i, group) in fade.groups.enumerated() {
            let chars = fade.range(of: i, length: length)
            guard chars.length > 0 else { continue }
            let glyphs = layout.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            var rects: [NSRect] = []
            layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, lineGlyphs, _ in
                let part = NSIntersectionRange(lineGlyphs, glyphs)
                guard part.length > 0 else { return }
                let x0 = part.location == lineGlyphs.location ? 0 : rect.minX + layout.location(forGlyphAt: part.location).x
                let x1 = NSMaxRange(part) >= NSMaxRange(lineGlyphs) ? width
                    : rect.minX + layout.location(forGlyphAt: NSMaxRange(part)).x
                rects.append(NSRect(x: x0, y: rect.minY, width: max(0, x1 - x0), height: rect.height)
                    .offsetBy(dx: x0 == 0 ? 0 : origin.x, dy: origin.y))
            }
            live.insert(group.location)
            let groupLayer: CALayer
            if let existing = groupMasks[group.location], existing.begin == group.begin {
                groupLayer = existing.layer
            } else {
                groupMasks[group.location]?.layer.removeFromSuperlayer()
                groupLayer = CALayer()
                groupLayer.add(fade.animation(from: group.begin), forKey: "fade")
                mask.addSublayer(groupLayer)
                groupMasks[group.location] = (group.begin, groupLayer)
            }
            groupLayer.frame = mask.bounds
            Self.setRects(groupLayer, rects)
        }
        for (location, entry) in groupMasks where !live.contains(location) {
            entry.layer.removeFromSuperlayer()
            groupMasks[location] = nil
        }

        // When the last group is at full ink the mask goes.
        fadeDone?.cancel()
        let done = DispatchWorkItem { [weak self, weak view] in
            if let self, let view { self.update(in: view) }
        }
        fadeDone = done
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.02, fade.end - now + 0.02), execute: done)
    }

    /// `layer`'s sublayers become opaque `rects`, reusing the ones it has.
    private static func setRects(_ layer: CALayer, _ rects: [NSRect]) {
        let rects = rects.filter { $0.width > 0 && $0.height > 0 }
        var subs = layer.sublayers ?? []
        while subs.count > rects.count { subs.removeLast().removeFromSuperlayer() }
        while subs.count < rects.count {
            let r = CALayer()
            r.backgroundColor = CGColor(gray: 0, alpha: 1)
            layer.addSublayer(r)
            subs.append(r)
        }
        for (sub, rect) in zip(subs, rects) where sub.frame != rect { sub.frame = rect }
    }
}
