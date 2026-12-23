---
number: 0194
title: Files and side chats are tabs of one side pane, one showing at a time
status: accepted
date: 2026-12-23
decided-by: "@Dyqmin"
affects: [docs/architecture/layouts.md, docs/architecture/files.md, docs/product/visual-design.md, docs/product/glossary.md]
---
## Decision

Amends ADRs 0074, 0112 and 0193. The first of three steps; Maximize and a Changes tab follow.

- **One pane** (component `sidePane`, a `SidePanel`) replaces the Files and Side chat panels. One tab shows at a time,
  and all share one width (300–1400 pt, starting at what Files had), so switching never wraps the Session's text again.
- **Its bar holds the pane's tabs** and a **+** menu. A tab closes with ×; closing the last one closes the
  pane. Open files are tabs in a second row, not pane tabs.
- **Each side chat is a pane tab**, named by its question; one not asked yet is "New side chat". + starts one, and lists the
  Session's side chats that have no tab. Closing a tab keeps the side chat. The side chat has no row of its own, and each
  one's field keeps its half-written question. Which ones have tabs is per Session and kept for the run.
- **One toggle for the pane**, at the window's top trailing corner whether it's open or closed. It opens the pane as it was, on
  Files when it has no tabs. The Session bar's folder button goes.
- **⌘⇧E and ⌘;** open the pane on their tab, switch to it, or close the pane when it's showing already. What opens a file,
  the changes or a side chat switches to its tab.
- **A tab is built when first shown and stays** until it or the pane closes, so scroll positions and a half-written question
  survive a switch. A hidden one keeps the size it had: a resize doesn't lay it out.
- **Remembered between launches:** whether the pane is open, its tabs, the one showing, the width. A side chat tab that
  comes back this way leaves the keyboard to the composer.
- **Debug stays a side panel of its own**, after the pane: it's for watching something else, so it doesn't hide it.
- `filesPanel` and `sideChat` name tabs now. As Layout components they draw nothing.

## Why

@Dyqmin wants one place beside the chat, as in Claude Code desktop and Antigravity, with room for more kinds of tab. Side
by side, Files and the side chat left the Session little width, and each needed its own bar and close button.

Measured (Release, against 0b8e3e5): a window resize with Files open takes 6.7 ms a frame against 6.6, and 6.9 with both
tabs built. Slides cost the same within the noise, and lay nothing out per frame.

## What it costs

- Files and the side chat can't be seen together.
- The side chat gets the pane's width, wider than its old 420 pt.
- Files has one row more at the top until its Files · Session · Git switch goes.
- A user's Layout file that names `filesPanel` or `sideChat` has to name `sidePane` instead.

## Alternatives considered

- **A pane tab per open file**, as in Antigravity: files would crowd out the other tabs.
- **One Side chat tab with a row of side chats under it:** tried; the pane tab said nothing, and + did nothing while it
  showed.
- **Only the shown tab built:** a switch would lose a half-written question and load the folder again.
- **Debug as a tab:** it would hide what it's used to watch.
