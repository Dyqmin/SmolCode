---
number: 0104
title: The Task list is shown in the transcript, headless runs get the task tools, and the question card goes one question at a time
status: accepted
date: 2026-12-03
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/architecture/runners.md, docs/architecture/cli-facts.md, docs/product/glossary.md]
---
**Changed since** (noted 2026-12-28): only the newest Task list shows, while its turn runs (ADR 0105), and `wrap_up` shows as a Next step card (ADR 0143).

## Decision

**Task list.** A call that changes the Task list (the desktop app's `mcp__ccd_turn__update_plan`, the CLI's
`TodoWrite`, `TaskCreate`, `TaskUpdate`) is no step: it closes the step group and becomes a Task list row, and
calls one after another share one row. The row shows the list as of its last call, rebuilt from the JSONL alone
(no model call, nothing read outside the transcript). Only the newest Task list row of the transcript shows every
item, as a quiet card: done (check), in progress (ring, tint, medium weight), not started (dashed circle).
Earlier ones read as one line, "Task list · 2 of 5 done · <current item>", that opens to the list as it was.
`update_plan` was hidden until now (ADR 0037, 0042); `wrap_up` stays hidden.

**Headless runs get the task tools.** `claude -p` on current models has none by default (cli-facts, "Task
lists"), so a Session run by the app never had a list. Headless spawns set `CLAUDE_CODE_ENABLE_TODO_TOOLS=1`,
next to the checkpointing variable (ADR 0059): the CLI's own opt-in, the counterpart of the desktop app's
launch option.

**Question card.** AskUserQuestion shows one question at a time, like the desktop app: "1 of 2" with arrows,
Skip (drops this question's answer) and Next, Answer on the last (Return). One answer is a radio group, several
are checkboxes; "Other" is a choice that opens a field; the question's `header` is a tag; the chosen option's
`preview` shows in a code box. Answering nothing allows without answers, as Skip did before.

## Why

@Dyqmin asked whether the app supports the desktop app's checklist and question card (screenshots of a desktop
Session) and then to implement both. The checklist is the quickest way to see where a Session stands
(principles: attention first); the transcript showed nothing of it. The question card showed every question at
once, with checkboxes even for one answer, and dropped `header` and `preview`.

## Limits

- A call whose result never arrives counts as done; one that fails after a list was remembered from it isn't
  undone until the transcript is read again.
- The Task list isn't in the Catch-up card or the sidebar yet.
- `CLAUDE_CODE_ENABLE_TODO_TOOLS` is undocumented; `scripts/check-claude-drift` doesn't cover it.
