---
number: 0202
title: The window's panel shell is AppKit, with a SwiftUI hosting view in each pane
status: proposed
date: 2026-12-23
decided-by: "@Dyqmin"
affects: [docs/architecture/layouts.md]
---
## Decision

Would supersede ADRs 0191, 0192 and 0201 and amend ADRs 0112 and 0195. The direction is @Dyqmin's; the design below isn't
built or reviewed yet.

- **One AppKit view, `PanelShell`, holds the panes**: sidebar, Session, side pane, Debug, each in its own `NSHostingView`. It owns
  their frames, the resize handles, the slides, Maximize, and the shade behind bars and content.
- **Frames come from one pure function** of the window's width and what's open, maximized and how wide (today's `PanelRow` rules).
- **A slide sets the final frames once, then Core Animation moves the layers** from where they were on screen, on the app's
  spring, cut off where it first arrives. Turning around starts from the presentation layer.
- **A pane moves with its leading edge unless it names another reference.** The Session names its readable column's leading edge.
- **The few pieces that move otherwise are slide anchors**: small hosted views whose place on screen the shell reads before and
  after layout. The Session's title, its trailing buttons, the environment card, a maximized pane's trailing buttons and file list,
  the floating composer. Without an anchor a piece moves with its pane, so a new tab needs none.
- **A closed or covered pane is `isHidden`**: kept built, but not drawn, clicked, or reached by Tab or VoiceOver.
- **Layout files keep their format.** A detail that isn't a row of panels goes in one pane as it is.

This removes `PanelRow`, `SlidingPanel`, `PanelSlides`, `PanelShift`, `ColumnShift`, `Overhang`, `FollowsSidebar`, `PanelLeaving`,
`PanelCoveringKey`, `finishLayout` and the focus workaround.

## Why

SwiftUI's layout and observation work against sliding panels: each fix in ADRs 0191 to 0201 worked around one of them.

A spike put the sidebar and the rest in two hosting views, slid by Core Animation. Release, Files maximized over a long file, 19
Sessions in the sidebar, 10 hides and 10 shows each, alternating, other apps running:

| | now | spike |
|---|---|---|
| gaps over 12 ms after the first, hide / show | 6.4 / 5.8 | 1.4 / 0.9 |
| energy per slide | 603, 653 mJ | 325, 345 mJ |
| instructions per slide | 1,558, 1,600 M | 1,543, 1,586 M |
| first gap, median, hide / show | 44 / 36 ms | 26 / 54 ms |

**It makes slides smooth; it doesn't shorten the wait before them.** The same work still runs before anything moves.

## What it costs

- SwiftUI's environment, coordinate spaces and preferences stop at a pane: what panes share is passed to each one.
- An anchor is a hosting view inside a pane.
- A layout pass of the shell must finish the panes' layout before it can place the anchors.

## Alternatives considered

- **Only moving whole panes, with no anchors:** when the sidebar hides, the chat's column goes about half as far as the title and
  the trailing buttons don't move, so they would jump on the first frame.
- **Staying with SwiftUI:** about six dropped frames a slide with other apps running.
- **Changing pane widths on every frame:** measured in ADR 0191, too slow.
