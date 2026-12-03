---
number: 0107
title: One-command groups are titled by their description, and answered questions show in the transcript
status: accepted
date: 2026-12-03
decided-by: "@Dyqmin"
affects: [docs/architecture/read-model.md, docs/architecture/cli-facts.md]
---
## Decision

Like the desktop app:

- **Group titles.** A step group with one visible step, a finished tool call with a `description`, is titled by
  that description in the finished form ("Pull master, temporarily stashing local edits" → "Pulled master,
  temporarily stashing local edits", `ActivityPhrase`, ADR 0106). A call that failed or was stopped keeps the
  description as written ("Switch to master and pull latest from origin"), as does one whose first word isn't a
  known verb. Groups of several steps keep the summary ("Ran 2 commands, ran a skill").
- **Answered questions.** An `AskUserQuestion` call closes the step group and gets its own row: a quiet card
  with each question and the answer under it ("Skipped" when left out, "Not answered" when nothing was). The
  answers come from the result line's `toolUseResult.answers`, else from the result text. While the answer is
  pending in a running turn the row stays out: the live question card (ADR 0104) asks.

## Why

@Dyqmin asked for both after comparing a desktop Session's history with ours ("yes please").
