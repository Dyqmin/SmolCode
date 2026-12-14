---
number: 0155
title: Step rows are plain tinted text and a chevron, like the desktop app; a running step's title shines slowly instead of working dots
status: accepted
date: 2026-12-14
decided-by: "@Dyqmin"
affects: [docs/product/principles.md, docs/product/visual-design.md, docs/architecture/read-model.md]
---
## Decision

Supersedes ADR 0092's pill for tool runs, Thinking and the other disclosure rows, and ADR 0105's working dots
(the running step's description and timer stay).

**Row.** The capsule and the symbol in a filled accent circle go. A disclosure row is its title in secondary
text (primary on hover), then the badge, diff counts and timer as before, then the chevron, at the secondary
text size, aligned with the reply's text. A failed group keeps its red symbol before the red title, so an error
is never told by color alone.

**Running.** While a step runs, its title stays where it is and a soft band of primary ink sweeps across it
left to right (1.6 s, eased), then rests until the next cycle (2.8 s in all). `LayerShine` runs it on Core
Animation (ADR 0146): a `CAGradientLayer` masked by the title, cycles set against the shared clock. Under
Reduce Motion there is no shine; the timer still says the step is running.

## Why

@Dyqmin: switching between the running group (dots, coral) and the finished group (hammer in an accent circle)
was "a little distracting"; they asked to "remove this pill/badge style and match claude code desktop, meaning a
regular text, a little tinted", and "while it's loading it should have a little slow shine effect, so user
knows that it's processing something". With no symbol to swap, a step finishing changes only its words.

## Limits

- The working dots and the `activity` palette color are no longer drawn anywhere; the color stays in the palette.
- The shine's look (band width, pace) was built, not yet checked in a live turn.
