---
number: 0048
title: Importing a Session files it like a new Session; Session search marks forks
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/workspaces.md]
---
## Decision

Narrows ADR 0046's import default. Importing an Unsorted Session (⌘↩, or the button's main action) files it
by the rule a new Session's first prompt uses (ADR 0047), never into an unrelated Section:

- its folder is inside a repo of this Workspace → that repo's Section;
- its folder is a scratch folder (ours under `Scratch/`, or the desktop app's `scratch-workspaces`) → the
  Section "No folder", made when missing;
- otherwise → a new Section for the folder: the folder becomes a repo of the Workspace, and the Session is
  moved there too (other Workspaces may share the folder).

The button says which ("Add to “storefront”", "Add to New Section “tool”", "Add to “No folder”"); its menu
still lists every Section.

Session search marks forks: a branch symbol and "fork" (or "fork of “…”" when the names differ) in the
list, and "fork of “…”" with the original's age in the preview header.

## Why

@Dyqmin asked to fix both rough edges left by ADR 0046: ⌘↩ put a Session whose folder matched no Section
into the first Section, and forks with the same name looked identical in the list.
