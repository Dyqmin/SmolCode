---
number: 0173
title: Attention signals follow events, not timers
status: accepted
date: 2026-12-17
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/read-model.md, docs/architecture/commands.md, docs/architecture/runners.md, docs/product/roadmap.md]
---
## Decision

Nothing in the app runs on a timer while nothing changes.

- **`ActivityMonitor`** has no repeating timer. `writing` (Sessions whose transcript grew in the last 10 s) changes
  only when one starts or stops writing; a one-shot timer at the earliest write's end takes it out and notes who
  stopped ("finished"). Each live pid in the registry has a process exit source (kqueue `NOTE_EXIT`, which also
  works for processes the app didn't start, and reports a pid that is already gone at once), so a crashed CLI that
  left its file behind drops without the 3 s check of every pid.
- **The app's own processes** are the ones running or ended less than `ownExitGrace` ago: a Runner's `lastActivity` is
  its exit time. This replaces the monitor's record of when it last saw each one, which needed the timer to stay fresh.
- **The badge, notifications, sounds and "reviewed while looking"** run whenever a signal they read changes
  (`withObservationTracking`) and when the app becomes or stops being active, not every second. They keep `needsYou`
  (who needs you) as a stored set; the menu bar, the Workspace card and its menu read that instead of every signal.
- **A sidebar row observes its own Session's state** (added 2026-12-28), not the signals behind it. `update` writes each
  state into an observable per Session, only when it changed, and has the list sorted again.
  Before, each row read every signal, so with 60 Sessions a turn starting or ending anywhere drew 60 rows and the list;
  now one row and the list. (Sorting both states first, to skip the list when no row moved, saved 0.8 ms of 9: dropped.) The row's context menu is a view of its own, as it reads every
  Section and what runs, and the query works out the cache hit ratio, which each row decoded from JSON.
- **The index leaves a dirty row alone** until it's consumed, and remembers the rows it saw dirty, so a change to one
  costs a `stat`; a rewritten file is still caught.
- **No database reads in views that redraw with these signals:** the Workspace card counts its repo Sections, and
  "Fork Session" asks the observed selected row.
- **The Runner pool's idle sweep (every 30 s) runs while a Runner has a process**, started by `start`, not from the
  app's launch on (the menu bar's Remote Control check creates the services).
- **Command discovery watches its folders themselves**, existing or not (FSEvents' `WatchRoot` reports one created
  later), not their nearest existing ancestor: for a repo without `.claude` that was the whole repo, so every file a
  build, git or an editor wrote there reached the app and was filtered path by path.

## Why

A Session writing elsewhere (another Claude Code session, this app's own development included) appends to its
transcript several times a second. Each append made the index rewrite the row, which re-ran every observation of the
index (the sidebar's query among them), set the monitor's `lastWrite`, which re-rendered every view showing an
Attention state, the sidebar list and the menu bar (with a database read on the main thread) included: ~14 M
instructions per append. Idle, the 1 s and 3 s timers woke the app about once a second.

Release, 60 s, same sitting: idle with synthetic Sessions 1.05 → 0.38 wakeups a second, 37 → 28 M instructions (the
rest is other apps asking for accessibility attributes, and the plan usage card's minute); a transcript growing every
0.5 s 2.41 → 0.30 % CPU, 1,706 → 111 M instructions, 258 → 8 mJ; real data, idle, 61 → 1 wakeups a minute; real
data with a repo without `.claude` in the Workspace while ~200 files a second change in it (a build) 0.68 → 0.11 % CPU,
570 → 13 M instructions per 30 s, the same as idle.

## Replaces / alternatives considered

- **Slower timers** (as in 9dd911c and c2ad348): still wake the app, and don't touch the cost of an append.
- **Keeping the 3 s pid check only while a process is live:** a Claude Code session is nearly always open somewhere,
  so it would never stop; the exit source is cheaper and immediate.
- **Comparing sizes before writing a dirty row:** it still writes on every append, since the size changes each time.

## Consequences

- A state that lasts less than a second (a turn ending while you look) is now seen; before, the 1 s timer could miss it.
- `needsYou` and the sidebar's states can be one main-actor turn behind the signals: a menu item's enabled state or a
  row's dot, never a missed notification.
- A dirty row's `size` and `mtime` lag the file until it's consumed; nothing outside the indexer reads them for a
  Session that isn't open.
