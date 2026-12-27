---
number: 0195
title: The side pane maximizes over the Session, which keeps its width underneath
status: accepted
date: 2026-12-23
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/layouts.md, docs/product/visual-design.md, docs/product/glossary.md]
---
**Changed since** (noted 2026-12-28): the AppKit shell does the covering (ADR 0202), and Attach as Context opens the floating composer instead of going back to the chat (ADR 0200).

## Decision

- **Maximize** (⇧⌘M, or the button beside the pane's toggle) makes the side pane cover the Session's panel. The sidebar and
  Debug stay.
- **The Session keeps its width and stays mounted**, so nothing wraps again on the way there or back. The row's widths don't
  change: the pane is laid out once over both places, then only moves, on the spring (`PanelCover`).
- **Once covered, the Session is moved out of sight**, where it gets no clicks, keys or VoiceOver.
- **What needs the chat brings it back:** choosing a Session, or putting something in the composer (a quote, Attach as Context).
  When Claude waits for an answer in the chat, the pane's bar shows **Needs you**; clicking it goes back.
- It isn't remembered: closing the pane, or the app, ends it.

## Why

Reading a diff or a long side chat wants the whole window, as in Claude Code desktop and Antigravity. The Session's text
is the expensive thing to lay out (ADR 0191), so its width must not change.

Measured (Release): 8.3–8.6 ms a frame maximizing, 9.1–9.5 going back; the longest frame, the first, 17–30 ms.

## What it costs

The Session's place exists while nobody sees it, so its memory isn't given back, and streaming still updates it.

## Alternatives considered

- **Widening the pane to the whole row:** the Session would be squeezed to nothing and wrapped twice.
- **Going back by itself when Claude needs you:** it would take away what's being read.
