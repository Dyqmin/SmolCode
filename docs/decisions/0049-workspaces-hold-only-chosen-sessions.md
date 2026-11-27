---
number: 0049
title: A Workspace holds only Sessions started in the app or imported; any Section can be deleted
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/workspaces.md, docs/product/glossary.md, docs/product/requirements.md, docs/architecture/cli-facts.md]
---
## Decision

Replaces the auto-assignment of ADR 0019 (and the removal rule of ADR 0047). A Session is in a Workspace
only when it was put there:

- started in the app (filed at its first prompt, ADR 0047), including a fork made here, which joins its
  parent's Section;
- imported through Session search (ADR 0046, 0048), or dragged or moved into a Section.

Sessions from the desktop app or a plain terminal are never added by folder, even when a Section has
that folder. They stay Unsorted ("in no Workspace") until imported. A repo Section's folder still matters:
new Sessions and imports in that folder are filed there, and its + preselects it.

- **Delete a Section** (header menu, any kind, with a confirmation that names the count): its Sessions leave
  the Workspace; a repo Section also takes its folder out of the Workspace. Transcripts are untouched, and
  Session search can import them again.
- **Remove from Workspace** just drops the assignment; "Sort Automatically" is gone.
- **Migration `v11-workspace-membership`:** folder auto-assignments go back to Unsorted. Those of Sessions
  the app ran headless (`entrypoint` `sdk-cli`) become ordinary assignments; the embedded terminal's
  Sessions (`cli`) can't be told apart from a plain terminal's and go back too. `session_removal` is dropped.

## Why

@Dyqmin wants the Workspace to be the app's own space: "It should display only sessions that you created in
this app, or imported." Adding a folder through an earlier import pulled in every Session of that folder
(56 in one Workspace, 1 of them run by the app), and a repo Section couldn't be deleted.

## Alternatives

- **Keep the old assignments as manual ones** and let the user delete the Section: rejected, the old rows
  are exactly the unwanted ones.
- **Mark Sessions the embedded terminal starts** (an env var or entrypoint) to keep them in the migration:
  not possible for past Sessions; new ones are filed at the first prompt anyway.
