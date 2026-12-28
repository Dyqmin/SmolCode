---
number: 0202
title: The window's panel shell is AppKit, with a SwiftUI hosting view in each pane
status: accepted
date: 2026-12-23
decided-by: "@Dyqmin"
affects: [docs/architecture/layouts.md, docs/architecture/files.md, docs/product/visual-design.md]
---
## Decision

Supersedes ADRs 0191, 0192 and 0201; amends ADRs 0112 and 0195.

- **One AppKit view, `PanelShell`, holds the panes**: sidebar, Session, side pane, Debug, each in its own `NSHostingView`. It owns
  their frames, the resize handles, the slides, Maximize, and the shade behind bars and content.
- **Frames come from one pure function** of the window's width and what's open, maximized and how wide (today's `PanelRow` rules).
  Panels are whole points wide (2026-12-28): a sidebar dragged to a fraction of a point made the transcript shake while text was selected.
- **A slide sets the final frames once, then Core Animation moves the layers** from where they were on screen, on the app's
  spring, cut off where it first arrives. Turning around starts from the presentation layer.
- **A pane moves with its leading edge unless it names another reference.** The Session names its readable column's leading edge.
- **The few pieces that move otherwise are slide anchors**: small hosted views whose place on screen the shell reads before and
  after layout. The Session's title, its trailing buttons, the environment card, the side pane's tabs, trailing buttons and file
  list, the floating composer. Without an anchor a piece moves with its pane, so a new tab needs none.
- **A closed or covered pane is `isHidden`**: kept built, but not drawn, clicked, or reached by Tab or VoiceOver.
- **Layout files keep their format.** A detail that isn't a row of panels goes in one pane as it is.

This removes `PanelRow`, `SlidingPanel`, `PanelSlides`, `PanelShift`, `ColumnShift`, `Overhang`, `FollowsSidebar`, `PanelLeaving`,
`PanelCoveringKey`, `finishLayout` and the focus workaround.

## Why

SwiftUI's layout and observation work against sliding panels: each fix in ADRs 0191 to 0201 worked around one of them.

Release, the sidebar sliding with Files maximized over a long file, 19 Sessions in the sidebar, 10 hides and 10 shows each,
alternating, other apps running:

| per slide | SwiftUI (746f61e) | AppKit shell |
|---|---|---|
| gaps over 12 ms after the first, hide / show | 9.0 / 8.6 | 1.0 / 0.9 |
| wait before it moves, median, hide / show | 53 / 48 ms | 36 / 43 ms |
| instructions | 1,400, 1,393 M | 355, 358 M |
| energy | 509, 497 mJ | 64, 58 mJ |

Most of the instructions went when the shell answered SwiftUI's question for its size itself. Memory and idle CPU are the same,
sidebar hidden or not.

## What it costs

- SwiftUI's environment, coordinate spaces and preferences stop at a pane: what panes share is passed to each one.
- An anchor is a hosting view inside a pane.
- A layout pass of the shell must finish the panes' layout before it can place the anchors.
- A step of a window resize takes about 0.35 ms longer (4.9 to 5.25 ms).
- A slide that's turned around starts from standing still.

## Alternatives considered

- **Parking the closed sidebar past the edge instead of hiding it:** no faster to show again, and Tab gets into it.
- **Only moving whole panes, with no anchors:** when the sidebar hides, the chat's column goes about half as far as the title and
  the trailing buttons don't move, so they would jump on the first frame.
- **Staying with SwiftUI:** six to nine dropped frames a slide with other apps running.
- **Changing pane widths on every frame:** measured in ADR 0191, too slow.
