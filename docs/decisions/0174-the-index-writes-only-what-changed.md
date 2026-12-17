---
number: 0174
title: The index writes only what changed, and the open Session in one write
status: accepted
date: 2026-12-17
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/read-model.md, docs/product/roadmap.md]
---
## Decision

- **The open Session is read at once.** `filesChanged(_:open:)` consumes the selected Session's new bytes instead of
  marking its row dirty for `AppModel` to consume right after: one write per change, not two.
- **Rows are written column by column** (`updateChanges`). GRDB runs an observation again only when a column it read
  changed; the sidebar's query doesn't read `size`, `mtime` or `readOffset`. `dirty` left `SessionSummary`: nothing
  showed it, and it flipped with every change.
- **The sidebar's `lastActivityAt` is read to the minute** (`strftime` in `SessionSummary.selectSQL`; ordering uses the
  column itself). Nearly every line the CLI appends carries a newer timestamp, so the sidebar's snapshot changed, and
  the list re-rendered, with every append of a Session being read; everything that shows it shows minutes at most.
  Its query still runs on such an append, off the main thread, and finds nothing new.
- **`AppModel.selectedSession` is published again only when something an append doesn't move on its own changed**
  (`SessionRecord.ignoringAppends`: size, offsets, `dirty`, `lastActivityAt`). No view of the selected Session shows
  those; the transcript still gets every size.
- A row is looked up by id with a statement compiled once per connection.

## Why

A Session open in the app while another process writes it (a Claude Code session in a terminal, this app's own
development included) cost ~39 M instructions per append: the row was written twice (dirty, then consumed), each write
ran every observation of the index again (the sidebar's query twice), and each new record re-rendered every view
reading the selected Session (the environment card, the top bar, the context bar, the menu bar).

Release, 60 s, the open Session growing by a line every 0.5 s, each line with the current time (as the CLI's lines
are), same sitting: 5.30 → 1.26 % CPU, 4,526 → 642 M instructions, 905 → 73 mJ (against 1c5bebf, before ADR 0173).
The main thread went from 954 to ~80 samples per 30 s, the transcript's own refresh included; what's left is reading
the new bytes and the one write, off the main thread.

## Replaces / alternatives considered

- **Throttling the open Session's reads:** it would delay the title, cache ring and context meter, a visible
  trade-off; the work per append was the problem, not how often it ran.
- **Comparing records with `removeDuplicates(by:)`** in the selection's observation: the transcript needs every
  size (a new Session's transcript has no file watcher until its file exists), so the comparison is made where the
  record is published.

## Consequences

- `selectedSession`'s `size`, `mtime`, `readOffset` and `dirty` can be behind the row; read the row (`store.session`) for
  those.
- An observation that reads a column the indexer writes runs again on every append of that Session, as before; one
  that doesn't isn't.
