---
number: 0138
title: Streaming text is paced and fades in on the spring, run by Core Animation under a mask
status: accepted
date: 2026-12-09
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/architecture/runners.md, docs/architecture/cli-facts.md, docs/product/principles.md, docs/product/visual-design.md]
---
## Decision

Dominik asked for streaming replies to feel smoother than words appearing as they land. Of the options Claude
proposed (pace the text; a soft leading edge; a per-word fade), he chose pacing with a soft edge, then asked
for it to cost less CPU; the Core Animation version below replaced a first one that redrew the text.

- **In the view only.** The in-flight rows hold the whole received text, as before; the row grows as text
  arrives. `ReplyNSTextView` masks its layer while new text fades in.
- **Pacing (`ReplyFade`).** Each change's new characters are cut into groups of 3 (at most 15 groups per
  change: a burst gets bigger groups, not hundreds of layers). Each group gets a start, spread over the time the
  text takes to arrive (the rate measured as it goes, smoothed over ~0.4 s), never more than 0.2 s behind it.
- **Fade.** From its start, a group's mask layer goes from clear to opaque on a `CASpringAnimation` with the theme
  spring, up to its first crossing of the target (~0.23 s with the default spring): the one spring, not a separate
  duration. The mask has an opaque part over the settled text; a group starting a line takes the gutter and a
  line's last group runs to the edge, so list markers, chips and cards fade in with their text. The app moves the
  rects when the text changes or the view resizes, and drops the mask when the last group is done.
- **Handoff.** The view that draws the text next (the JSONL row replacing the in-flight row, or the in-flight
  row's view made again) takes over the fade when its text starts with the streaming text (within 0.5 s), so
  the end of the reply doesn't pop at the swap. A reply shown fresh with more than 64 characters doesn't fade.
- **Reduce Motion:** neither; text shows as it arrives.

## Why

The CLI sends text in uneven chunks (cli-facts, "Text delta cadence"): ~11 characters every 35 ms, or bursts
around tool calls. Pacing spreads them out; the fade makes the end of the reply a soft edge. A fade by age, not
by distance from the end, settles by itself when the text stops. Blur, slide or scale per word was rejected as
attention-seeking.

CPU for the `plain` fake turn (`scripts/dev/perf stream`, Release, three runs each), against ~1.40 s before:

- First version, pacing in the model (`TextReveal`, 30 Hz ticks re-parsing and re-measuring the row) and a fade
  redrawn on a display link (`ReplyLayoutManager.drawGlyphs` with alpha): ~1.61 s (+14%; 60 Hz ticks: +40%).
- This version: ~1.46 s (+4%). Core Animation runs the fades outside the app (the render server's share isn't in
  that number), and they keep going while the main thread is busy.

## Consequences

- A line's space appears when its text arrives; its words fill it in up to ~0.2 s later.
- Reply text views are layer-backed (`wantsLayer`), not only while fading.
- The mask's coordinates follow the view's layer flipping (`isGeometryFlipped`); its rects are checked by eye
  (scratch build), not by tests, which cover the schedule and the handoff.
- `drawBackground` looks only at code blocks in the drawn range (each redraw of a long reply walked all of it).
- Thinking isn't paced (it's collapsed while it streams).
