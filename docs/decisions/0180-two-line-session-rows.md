---
number: 0180
title: Sidebar Session rows have two lines, the second with the time since activity and the pull requests
status: accepted
date: 2026-12-19
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md, docs/architecture/workspaces.md]
---
## Decision

Amends ADR 0108 (the one-line row) and ADR 0177 (where the PR badge sits).

A Session row in the sidebar has two lines (`SessionRowLabel`):

- **Line 1:** the title (still fading out at its end, `FadingTitle`), the forks chevron right after it on a Session
  with forks, and the cache ring with the Attention dot at the end.
- **Line 2:** how long ago the Session was last active, then the PR badge (ADR 0177) at the end. The time is
  caption size, secondary ink (the selection's text at 60% on the selected row), monospaced digits:
  "now" in the first minute, then "5m ago", "3h ago", "2d ago", and a date ("Dec 3") after a week
  (`RelativeTime.ago`). VoiceOver reads it after the title.
- **No timer:** the time sits in a `TimelineView` whose schedule (`RelativeTime.Schedule`) has an entry only where
  the label changes: each minute in the first hour, then hourly for a day, then daily for a week, then none. The
  index reads `lastActivityAt` to the minute, so every row's entries fall on the same wall-clock minutes and the
  rows move on together, 1 ms after the boundary. Like the cache clock's (read-model.md), the schedule ends on
  `.distantFuture`, never by running out. A new message changes `lastActivityAt`, which restarts it.

## Why

Dominik asked to see a row with the whole name and its dot on the first line, and when it was last active with its
PRs on the second. Tried on a branch, he kept it.

**Cost:** Release builds on the perf fixtures, 60 s windows, against main before the PR work (52ac1a7): idle,
another Session writing and the open Session writing came out the same or lower in interrupt wakeups and
instructions; the minute after writing, 33 wakeups against 27 and 20 M instructions against 18 M, within
run-to-run noise. The real
index wasn't measured; at most one wakeup a minute is expected while a row was active in the last hour.

## Alternatives considered

- **A shared timer for the sidebar:** ADR 0173 moved the sidebar's signals off timers; a schedule that wakes only
  where a label changes costs nothing once every row is older than a week.

Open, for later: whether a long title should wrap instead of fading, and whether one-line rows stay as a setting.
