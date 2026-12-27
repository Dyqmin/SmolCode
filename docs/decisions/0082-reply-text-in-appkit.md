---
number: 0082
title: A reply's Markdown is one selectable AppKit text, so a selection runs across paragraphs, lists, code and tables
status: accepted
date: 2026-11-30
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/read-model.md]
---
**Changed since** (noted 2026-12-28): tables have no card (ADR 0087).

## Decision

- A reply's blocks are drawn as **one** read-only, selectable `NSTextView` (`ReplyTextView`, AppUI) instead
  of one SwiftUI `Text` per block. `ReplyTextBuilder` turns the parsed `MarkdownBlock`s into one
  `NSAttributedString` with the transcript's tokens (sizes, line and block spacing, colors); code cards and
  their language label, table cards, inline-code chips, quote bars and rules are attributes drawn by
  `ReplyLayoutManager`. What reads as text is selectable text; the label and the cards aren't.
- Tables are `NSTextTable` cells. Code keeps the colors `MarkdownBlocks.parse` worked out.
- Row heights come from `ReplyTextCache`: the built text per reply (by blocks and style) and its height per
  width, measured with one shared TextKit stack, never with a view.
- The text view has no scroll view (scrolling goes to the transcript), and its context menu is Copy and
  Select All. Clicking elsewhere clears its selection.
- Scope is one reply ("level 1"). A selection doesn't cross into the next reply, a prompt or a tool row;
  selection across the whole transcript would mean one text for the whole transcript and is a separate
  decision.
- The SwiftUI renderer (`MarkdownView`) stays for comparison behind `-replyRenderer swiftUI`, and for native
  reports; it goes once this has been lived with.

## Why

@Dyqmin couldn't drag a selection from a paragraph into a bullet: SwiftUI text selection on macOS stops at
the edge of each `Text`. The desktop app selects across everything. @Dyqmin chose per-reply selection first,
and asked for both renderers to be benchmarked.

**Benchmark (2026-11-30, M-series Mac, debug build, 60 replies from `make-fixtures --markdown`).**
`REPLY_BENCHMARK=1 swift test --filter ReplyRendererBenchmarks`, median of 3 fresh processes each:

| | SwiftUI | AppKit | |
|---|---|---|---|
| Measure 60 row heights, cold | 450 ms | 195 ms | −57% |
| Measure 60 row heights, warm | 425 ms | 71 ms | −83% |
| Lay out and draw 60 replies | 1,801 ms | 438 ms | −76% |
| Streaming update (parse, measure, draw), median | 21.9 ms | 16.5 ms | −25% |
| Streaming update, 95th percentile | 49.0 ms | 30.2 ms | −38% |
| Memory with 60 reply views alive | 200 MB | 218 MB | +9% |

The last row keeps 60 hosting views alive, which the transcript never does (it keeps the visible rows).
In the app (scratch copy, the same Session, 2 runs each): footprint after opening 77 vs 74 MB, after
scrolling through all of it 112 vs 95 MB; a 150-step scroll sweep with 3.0 s of pure delay took 7.7 vs
5.3 s cold and 5.1 vs 3.9 s warm (time over the delay is main-thread work). Streaming a turn with the scroll
trace: no jumps with either (0 of ~180 display passes).

## Replaces / alternatives considered

- **Prose runs only** (code and tables stay SwiftUI views): smaller change, but a selection would still stop
  at every code block and table.
- **One text for the whole transcript** (selection across replies, like the desktop app's web view): a rewrite
  of the transcript (lazy rows, streaming, scroll anchoring, memory); left for later.
- **A web view:** selection for free, but against "native and calm" and the memory budget.
- Cost: the look is drawn twice for now (two renderers), tables lay out by AppKit's rules rather than a
  SwiftUI grid, and right-click shows only Copy and Select All.
