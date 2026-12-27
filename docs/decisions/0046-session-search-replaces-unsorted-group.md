---
number: 0046
title: Session search, with a preview, replaces the Unsorted group in the sidebar; opening an Unsorted Session imports it
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/glossary.md, docs/architecture/workspaces.md]
---
**Changed since** (noted 2026-12-28): the button at the sidebar's foot is gone; Import Session… is in the File menu (ADR 0208).

## Decision

The sidebar no longer lists Unsorted. In its place, an **Import Session… N** button at the sidebar's foot
opens **Session search** on Unsorted. The same dialog finds any Session (⌘K, the magnifier in the top bar).

- **Scopes:** This Workspace, Unsorted (with its count), All. A sheet, 980 × 620.
- **List:** most recent first. Typing ranks by fuzzy match, word by word, over the Session's name, folder,
  branch and Section; the name counts most. Prompt text is matched by full-text search (every word as a
  prefix) and those Sessions follow, with the matching prompt shown. Fuzzy matching never runs over prose:
  a subsequence matches almost any long text. Automated runs are never listed.
- **Preview:** where the Session lives (Workspace › Section or Unsorted, folder, branch, date) and the last
  40 rows of its transcript, read from the JSONL like the transcript itself (no process), 120 ms after the
  highlight settles.
- **Keys:** ↑↓ move, ↩ opens, Esc closes. A double click opens.
- **Open** selects the Session; one in another Workspace switches the sidebar to that Workspace first.
- **Opening an Unsorted Session imports it** first, with a Workspace open (2026-11-27, was ADR 0050; before that, ⌘↩ imported and ↩ only
  opened). The open Session is always in the sidebar, under a Section. Without any Workspace, opening just opens.
- **Where it goes** (2026-11-27, was ADR 0048): by the rule a new Session's first prompt uses (ADR 0047), never into an unrelated Section:
  - its folder is inside a repo of this Workspace → that repo's Section;
  - its folder is a scratch folder (ours under `Scratch/`, or the desktop app's `scratch-workspaces`) → the Section "No folder", made when
    missing;
  - otherwise → a new Section for the folder: the folder becomes a repo of the Workspace, and the Session is moved there too (other Workspaces
    may share the folder).

  The preview's button says which ("Open in “storefront”", "Open in New Section “tool”"); its menu opens it in another Section instead.
- **Forks are marked:** a branch symbol and "fork" (or "fork of “…”" when the names differ) in the list, and "fork of “…”" with the original's age
  in the preview header.

## Why

@Dyqmin has many Unsorted Sessions: scrolling the group to find one was hard, and titles are often vague or
repeated (forks share the name). A preview of the conversation tells them apart; one dialog serves import
and search, here or in any Workspace.

First ⌘↩ put a Session whose folder matched no Section into the first one, and opening one without importing left it in the main pane but missing
from the sidebar. @Dyqmin: "we should embrace the user experience so the UI is more predictable and natural". The preview already covers looking
without importing.

## Replaces / alternatives considered

- **The collapsible Unsorted group** (workspaces.md, M1), with the 300 most recent rows.
- **The jump bar's Session Picker** stays for the current Section (⌃3); it has no preview.
- **An open Unsorted Session in a temporary "Open" group in the sidebar** until imported: it's Unsorted again under another name.
