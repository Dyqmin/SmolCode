---
number: 0235
title: A harness's conversation is known by the harness and its ID, not by the ID alone
status: accepted
date: 2026-12-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/architecture/adding-a-harness.md]
---
## Context

`harness_thread` (ADR 0213) pairs a Session started here with the ID its harness picked for the conversation. The ID was unique by itself, and the index
and the drivers looked Sessions up by it alone. Codex's are UUIDs. A third harness may count its own, or take an ID from elsewhere: two Sessions would
then share one, and the second one's start would fail or take the first one's row.

## Decision

- **The key is the harness and its ID.** `v30-threads-per-harness` makes the table again with that uniqueness and copies every row; SQLite can't drop a
  column's own. The columns stay, so an older version of the app still reads it.
- `threadSessions()` answers by harness, each driver gets only its own, and the indexer looks for the file's harness.
- **Not the Account.** A Codex thread keeps its ID when its folder is copied to another Account's, and is then one Session, the first folder's (ADR 0228).
  With the Account in the key it would become two.

## Limitation

The key covers the Sessions started here, which have a row in `harness_thread`. One started elsewhere has none, and takes its raw thread ID as its
Session ID (`SessionIndexer.sessionID`). Session IDs are one namespace for the whole app, so two harnesses' outside conversations with the same ID would
still collide. Codex's and Claude Code's are UUIDs, so they don't today. This has to be solved before a harness is added whose IDs may overlap with
another's ([adding a harness](../architecture/adding-a-harness.md)).

## Alternatives considered

- **Prefix the ID with the harness:** every place that sends it to the harness would have to take the prefix off.
- **Wait for the third harness:** the migration would come together with everything else that's new then.
