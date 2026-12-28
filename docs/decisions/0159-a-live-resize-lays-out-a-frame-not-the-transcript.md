---
number: 0159
title: A window resize lays out what changed in one pass; the transcript's offscreen heights settle afterwards, a few rows a frame
status: accepted
date: 2026-12-15
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/architecture/layouts.md, docs/architecture/runners.md, docs/architecture/process-lifecycle.md]
---
## Decision

Every frame of a live resize does one layout pass of what changed, and nothing that can wait:

- **No `.inspector` on the window.** The Debug panel (⌥⌘I) is a plain trailing panel beside the content while it
  shows, resizable from its leading edge (`PanelResizeHandle`). `.inspector` wraps the whole window in a split view
  and a second hosting view whether it shows or not.
- **The aside card's column shift is worked out at layout time** (amends ADR 0103's mechanism, not its look). The
  `aside` container publishes the card's room (`asideReserve`, `floatingInsets.trailing` through an `overlay`),
  which changes only when the card shows, hides or changes size; each readable column computes its own shift from
  its own width (`AsideRoom.columnShift`): `readableColumn` in a `Layout`, the transcript in its scroll view's
  `tile()`. The `overlay` publishes its width only when it has a `trailing` child, the only reader.
- **AppKit views hosted in SwiftUI give their size** (`sizeThatFits`: the transcript's scroll view, the composer's
  field); SwiftUI no longer sizes them through Auto Layout. The transcript's hosting cells fill their cell by frame,
  with no constraints and no intrinsic size. The transcript table reads its insets itself, so its parent's body
  (with its database and disk checks) doesn't run when they change.
- **Rows during a live resize** (and a panel edge's drag, ADR 0157): a plain reply row's height is its text's
  height plus a fixed overhead (everything else in it is one line), recorded whenever the SwiftUI sizer measures
  it; the text's height comes from the visible text view's own layout at the new width (`heightInView`), which
  then has nothing left to lay out. A view that doesn't get that width wraps its text at its own width again in its
  next layout pass (`ReplyNSTextView.layout`). Other rows go through the sizer, one sizer per kind of row,
  measuring rows without their identity so the sizer's view graph is updated in place, not rebuilt. The sizer's text
  views are never filled (`transcriptMeasuring`); sent prompts' text is built and measured once per width
  (`PromptTextCache`). What the user reads stays put for the whole resize: the end, or the top visible row.
  Cells do the same since 2026-12-28: a cell keeps its prompt, reply or step group's views for the next row of that kind, not
  only the sizer. In a prototype, scrolling onto new rows took 6.75 → 5.9 s of CPU over the same distance. What a row's
  views remember is tied to the row (read-model.md); rare kinds, whose state isn't worth resetting, are still made for each row.
- **When a resize ends (or the column changes otherwise), only the rows on screen are re-measured.** Every other
  height becomes an estimate (stale, not invalid) and is re-measured a few milliseconds at a time on later turns
  of the run loop, nearest the reading position first, keeping the reading position; a row shown before then is
  measured when it's shown.
- **A column change is handled once the scroll view's tile is done** (`TranscriptScrollView.isTiling`). Inside it the
  table first takes the new frame less the old insets, a width it doesn't keep: opening the Files panel beside a wide
  Session went 776 → 146 → 776 pt, and a 5 pt step of a live resize narrowing a wide window 776 → 771 → 776.
  Measured there, the visible replies were laid out at that width and stayed wrapped at it in their wider views (a
  reply squeezed into a 98 pt strip over its old picture), and every row's height went stale for nothing.

Measured with `scripts/dev/perf resize` (Release, the bench Session, a 240-step live resize; ms per step, from the
frame change to the committed display): window 1615 → 1115 pt: 13.3 → 8.1; 1200 → 750 pt (text reflowing every
frame): 14.9 → 9.8; the end of the resize: 28 → 10. Without the inspector alone a step was 1.6–1.8 ms shorter.

## Why

@Dyqmin's screen recording showed the window's edge trailing the pointer by a few hundred pixels while he
resized it, next to a terminal that kept up. A step took 13–15 ms, past a 120 Hz frame (8.3 ms), and a resize's
end froze the window for one or more frames. Most of a step was framework work done again because state changed
during layout: the aside card's shift as SwiftUI state (a second layout pass per frame), SwiftUI sizing AppKit
views through Auto Layout, the inspector's extra hosting view; then each visible reply laid out twice (once to
measure, once to show) and every decoded row re-measured when the resize ended.

## Replaces / alternatives considered

- **TextKit 2:** as fast as TextKit 1 at a new width (2.3 vs 1.9 ms for a 4,800-character reply) and without
  `NSTextTable`; no gain.
- **Core Text with typesetters kept per paragraph:** re-wraps the same reply in 0.15 ms instead of ~2, since it
  doesn't shape the text again. It would mean drawing, selection, links and accessibility of replies of our own;
  measured, text is ~1.5 ms of a ~10 ms step, so it's left for when the rest is gone.
- **A custom virtualized document view instead of `NSTableView`:** the table's own work is a small share; not worth
  the rewrite.
- **The title bar's scroll view tracking** (AppKit re-checks every scroll view on every geometry change for the
  scroll edge effect, ~5% of a step) has no opt-out; `titlebarSeparatorStyle = .none` changed nothing.
