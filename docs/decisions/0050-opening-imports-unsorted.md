---
number: 0050
title: Opening an Unsorted Session from Session search imports it
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/workspaces.md, docs/product/glossary.md]
---
## Decision

Narrows ADR 0046 and 0048. With a Workspace open, opening an Unsorted Session from Session search (↩, a
double click, the button) imports it first, by the rule of ADR 0048, then opens it. The open Session is
always in the sidebar, under a Section the jump bar names; "Unsorted" no longer shows for an open
Session.

The preview's button says where it goes ("Open in “storefront”", "Open in New Section “tool”"); its menu
opens it in another Section instead. ⌘↩ is gone (↩ does the same). Without any Workspace, opening still
just opens.

## Why

@Dyqmin opened a Session from search and it showed in the main pane, missing from the sidebar, with
"Unsorted" in the jump bar: "we should embrace the user experience so the UI is more predictable and
natural". The preview already covers looking without importing.

## Alternatives

- **Show it in a temporary "Open" group in the sidebar** until imported: rejected, it's Unsorted again
  under another name.
