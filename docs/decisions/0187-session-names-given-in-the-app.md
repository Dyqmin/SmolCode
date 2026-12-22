---
number: 0187
title: Renaming a Session names it in the app only
status: accepted
date: 2026-12-22
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/workspaces.md, docs/architecture/read-model.md, docs/product/requirements.md]
---
## Decision

- **Rename Session…** is in a Session row's menu and in the Session menu. The name is stored in the app's index
  (`session_name`) and shows wherever the app names the Session. The dialog says that other apps keep the original.
- **It wins over every title in the transcript,** later ones included, until **Use Original Name** removes it.
- Session search finds a renamed Session by its original name too.

## Why

Claude's titles often don't tell similar Sessions apart, and forks start with their parent's. The app never writes to a
Session's transcript (principle 2), and a name kept in the app works at once for any Session, without a process.

## Alternatives considered

- **The CLI's `rename_session`** (cli-facts): the CLI writes the title itself, so the terminal would show it too, but it needs
  a running process, and naming an old Session would start one.
- **A column on `session`:** the indexer writes whole rows from its own copy, so an append at the wrong moment would undo
  a rename.
