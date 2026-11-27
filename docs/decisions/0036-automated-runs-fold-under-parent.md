---
number: 0036
title: Automated runs fold under the Session that started them
status: superseded by 0038
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/glossary.md, docs/architecture/read-model.md, docs/architecture/workspaces.md, docs/architecture/commands.md]
---
## Decision

A Session whose cwd is inside a temp folder (`/tmp`, `/var/folders`, and their `/private` forms) is an
**Automated run**. Runs are kept out of Sections, Unsorted, Workspace counts and prompt history.

- If a path component of the cwd is a UUID (a Session ID), that Session is the run's parent. A parent
  Session shows the number of its runs and a disclosure that lists them (newest first, fetched only while
  expanded, at most 300).
- Runs whose parent is unknown are listed in a collapsed **Temporary** group below Unsorted.
- Runs are read like any Session: selecting one opens it, expands its parent, and the jump bar shows the
  parent's Section. They can't be moved into a Section.
- The index stores `isRun` and `runParentId` (migration `v5-runs`, which classifies existing rows from
  their cwd); `RunClassifier` (SessionIndex) holds the rule as a pure function.

## Why

- In @Dyqmin's real data, 1,102 of 1,248 Sessions were `claude -p` runs that one Claude session started
  from its scratchpad (`/tmp/claude-<uid>/<folder>/<session id>/scratchpad/…`), each repeating one of the
  user's prompts with at most one reply. They buried the real Sessions and looked like lost conversations.
- They carry the parent's `entrypoint` (cli-facts, "Entrypoint"), so the folder is the only reliable sign.
- Folding them under the parent keeps them findable without spending the sidebar on them.

## Replaces / alternatives considered

- **Hide temp-folder Sessions behind a toggle**: simpler, but loses the link to the Session that ran them.
- **Show everything**: the user can delete the runs with `claude purge`, but the app never writes to
  `~/.claude`, and new runs would keep appearing.
- **Detect runs by `entrypoint`**: impossible; runs inherit it.
