---
number: 0151
title: Step group titles name a single edited file, count failures and auto mode refusals, and show lines changed
status: accepted
date: 2026-12-10
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/read-model.md, docs/architecture/cli-facts.md, docs/product/visual-design.md]
---
## Decision

Refines ADR 0043, which left a collapsed group unmarked when a step in it failed. Like the desktop app now
does, a step group's title carries:

- **The file, when it edited one:** "Ran 5 commands, edited app-language-scopes.ts"; "Created
  analyze-chunks.mjs" for a Write whose result starts "File created". Two or more stay "edited 2 files".
- **A badge:** "Failed" (one step) or "2 failed" in red; "Blocked" or "1 blocked" in tertiary for calls auto
  mode's classifier turned down (cli-facts, "Auto mode denials"). Failures win when both. None while a step of
  the group runs.
- **The lines changed:** the edits' `+N −M` in the diff colors, a zero side left out ("−2").

A refused call reads "Blocked" with a `shield` inside the group (`Interruption.ToolStop.blocked`), its result
replaced by "Auto mode blocked it: <reason>", as "Stopped" and "Declined" replace the CLI's text.

## Why

With narration back (ADR 0147), groups are short and the desktop app's titles say what each did at a glance:
which file, whether something failed or was blocked. Ours said "Ran 3 commands, edited a file" for all of it,
and a failure or refusal was only visible once expanded.

## Alternatives considered

- **Keep ADR 0043's unmarked groups:** errors stay findable only by expanding, which is what the desktop app
  moved away from.
