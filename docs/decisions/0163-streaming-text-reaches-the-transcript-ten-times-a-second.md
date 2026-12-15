---
number: 0163
title: A streaming reply's text reaches the transcript at most ten times a second
status: accepted
date: 2026-12-15
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/architecture/runners.md]
---
## Decision

- **`SessionRuntime` holds text and thinking deltas back** and publishes them to `inFlight` at most every 100 ms
  (`publishInterval`): the first delta after a quiet stretch at once, the ones after it together when the 100 ms are up.
- **Anything else that reads or changes the in-flight rows publishes what was held back first:** a block's start or
  end, the message's end, the `assistant` event, an approval request, the turn's `result`, reconciling with the JSONL,
  dropping a reply that was never written. So the swap to the JSONL rows works as before (nothing renders twice), the last characters of a
  block never wait for the timer, and an approval's reason (the text streamed before it) is whole.
- The fade (ADR 0138) is unchanged: it measures the rate the text arrives at and spreads each batch's characters over
  the time to the next batch.

`scripts/dev/perf stream`, whole turn, Release, same sitting, against fee9419 (the per-update fixes before it):
`thinking` (2,400 characters) 8.6 → 4.9 G instructions, 2.15 → 1.08 J; `long` (9,600 characters) 49.0 → 20.7 G,
11.5 → 3.8 J. Against the app before both: 9.4 → 4.9 G, 2.43 → 1.08 J; 52.1 → 20.7 G, 13.1 → 3.8 J. CPU time fell less
(2.68 → 2.06 s, 9.4 → 6.9 s): lighter work runs on efficiency cores, where it takes longer.

## Why

Every update of a streaming reply runs the whole chain: SwiftUI evaluates the transcript again, the reply's Markdown
is parsed and its attributed text built again, the sizer measures the row, its cell lays it out, the text view lays
out and redraws its end, and the fade's mask moves. The CLI sends a text delta every ~35 ms of ~14 characters
(cli-facts, "Text delta cadence"), so the chain ran ~28 times a second for a few characters each time: about a third
of a core while a reply streamed, ~2 J for 6 s of text, and more as the reply grew.

The fade already paces the text: a batch of ~35 characters every 100 ms fades in over the 100 ms to the next one, as
~14 every 35 ms did over 35 ms. What changes is up to 100 ms more before characters start to show, less than the
fade's own lag (up to 0.2 s), and a new line's room opening at most ten times a second.

## Replaces / alternatives considered

- **Coalescing to the next frame:** deltas arrive ~35 ms apart, so nothing merges (176 updates a turn instead of 174).
- **66 ms (15 a second):** −38% instructions and −44% energy in the text, against −53% and −60% for 100 ms. If 100 ms
  reads as stepped, it's this one value.
- **Pacing in the view** (the table's coordinator observing the tail itself, outside SwiftUI's update): it saved a
  little more (−65% instructions) by also skipping SwiftUI's pass over the transcript, but needs its own ordering with
  the reload that brings the JSONL rows; pacing in the model covers the side chat too.
- **Only doing less per update:** the per-update fixes (fee9419) saved ~10%; the rest is the chain itself, run per
  delta.

## Consequences

- `inFlight` can be up to 100 ms behind the stream between other events; nothing reads it for the newest text but the
  rows.
- Tests that are about reconciling set `publishInterval` to zero; `textDeltasArePublishedAtMostEveryInterval` covers
  the pacing.
