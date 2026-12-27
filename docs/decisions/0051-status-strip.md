---
number: 0051
title: A configurable status strip beside the composer replaces the in-field context meter
status: superseded by 0057
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/read-model.md, docs/architecture/cli-facts.md, docs/product/glossary.md, docs/product/requirements.md]
---
## Decision

The context meter moves out of the composer's text bar into the **Status strip**: small rows to the right of
the text bar, one per item. Settings ("Next to the composer") picks the items:

- **Context**: the Session's context use (default on). Clicking it opens a popover with the tokens, the
  window, past compactions and **Show Breakdown**, which opens the `/context` report (the CLI's
  `get_context_usage`, starting the Session's process only on that click; no API call).
- **5h** and **Week**: the plan's five-hour and weekly use (default on), from the latest `rate_limit_event`
  of any headless turn the app ran, kept across launches. A window past its reset shows "–" until the next
  turn. The tooltip says when the value was read.
- **Cache**: the selected Session's prompt-cache time left, the Cache ring's estimate (default off).

Rows are static; values change on a reply or every 30 seconds, without animation.

## Why

@Dyqmin wants the readouts customizable: "people wanted to see 5h % limit, weekly limit, warm cache timeout,
and ofcourse current session context limit", outside the text bar. They also asked for a detailed context
view like the desktop app's panel.

## Limits

Plan limits have no source without a process: the JSONL doesn't record them, and the app writes nothing to
`~/.claude` (so no status-line hook). They update only when the app runs a headless turn, and can be behind
use in the desktop app or a terminal. Reported to @Dyqmin.

## Alternatives

- **Run `/usage` headless on a timer** for fresh limits: rejected, it spawns processes while only viewing
  (principle 1).
- **A breakdown always on screen** like the desktop app's panel: needs a running process per viewed
  Session; the popover asks first.
