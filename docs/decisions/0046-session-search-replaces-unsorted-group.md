---
number: 0046
title: Session search, with a preview, replaces the Unsorted group in the sidebar
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/glossary.md, docs/architecture/workspaces.md]
---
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
- **Keys:** ↑↓ move, ↩ opens, ⌘↩ imports an Unsorted Session, Esc closes. A double click opens.
- **Open** selects the Session; one in another Workspace switches the sidebar to that Workspace first.
- **Import** (Unsorted only) is a manual move into one of this Workspace's Sections. The default target is the
  repo Section that contains the Session's folder (it's Unsorted when Workspaces share that repo), else the
  first Section; the menu lists every Section and "Add Folder to This Workspace", which adds the folder as a
  repo so all its Sessions sort automatically. The Session then opens.

## Why

@Dyqmin has many Unsorted Sessions: scrolling the group to find one was hard, and titles are often vague or
repeated (forks share the name). A preview of the conversation tells them apart; one dialog serves import
and search, here or in any Workspace.

## Replaces / alternatives considered

- **The collapsible Unsorted group** (workspaces.md, M1), with the 300 most recent rows.
- **The jump bar's Session Picker** stays for the current Section (⌃3); it has no preview.
