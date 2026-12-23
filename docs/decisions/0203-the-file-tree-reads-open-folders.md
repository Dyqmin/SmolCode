---
number: 0203
title: The file tree reads the open folders from disk, and git only marks them; ignored files show dimmed
status: proposed
date: 2026-12-23
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/files.md, docs/architecture/overview.md, docs/product/glossary.md, docs/product/principles.md, docs/product/visual-design.md]
---
## Decision

Amends ADRs 0112 (which files the tree lists) and 0169 (one listing at a time).

- **The tree comes from disk, a folder at a time** (`FolderReader`): the Session's folder and the open ones when the tab
  opens, any other when it's opened (or listed from the path bar). The same in and outside git, with no limit on files.
- **Git only marks it,** after it shows: `git status` for the dots, `git check-ignore` for what's ignored, asked only about
  the folders read. One run of each at a time. The tree never waits for git.
- **Everything shows** but `.git` and `.DS_Store`: `.env`, build output, empty folders. What git ignores, and everything
  under it, is dimmed. No toggle.
- **A change on disk** reads again only the folders already read, the changed ones and those below them, and updates their
  rows in place. Changes only inside `node_modules`, `.build` or `DerivedData` still don't run git.

## Why

- Closing the panel drops its data (ADR 0112), so every opening listed the whole repository again before showing a row, and
  waited for `git status` too: seconds in a large repository, for the few dozen rows on screen.
- `.env` files and build output are often what one wants to look at, and couldn't be opened from the tree.

## Replaces / alternatives considered

- **Keeping the listing after the panel closes, and showing it before `git status` ends:** the first opening and every
  change on disk still list the whole repository.
- **Hiding ignored files, or a toggle:** hiding was ADR 0112's; dimmed they're out of the way and still reachable.
- **`git status --ignored`:** searches the whole repository for ignored files, for the few folders open.
