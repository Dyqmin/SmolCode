---
number: 0072
title: /plan switches the Session to plan mode over the control channel; a proposed plan opens beside the transcript and takes comments on selected text
status: proposed
date: 2026-11-29
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/commands.md, docs/architecture/runners.md, docs/architecture/cli-facts.md, docs/architecture/layouts.md, docs/product/glossary.md, docs/product/visual-design.md]
---
## Decision

**Entering plan mode.** `/plan` is a native command (`.intent(.planMode)`): headless has no `/plan`
(cli-facts, "Plan mode"). With a running process it sends the `set_permission_mode` control request with
`mode: "plan"`; with no process the next start passes `--permission-mode plan`. `/plan <text>` enters plan
mode and sends the text. While the Session is in plan mode the composer shows a **Plan mode** chip next
to the text bar; clicking it (or `/plan` again) goes back to the mode the Session had before. The mode
the app shows always comes from the CLI (`system/init` and `system/status` `permissionMode`), never from
what the app asked for.

**A proposed plan.** When the CLI asks to approve `ExitPlanMode`, the approval card is short: "Claude
proposed a plan", its title (the plan's first heading), **Open plan**, and the buttons **Reject**,
**Revise…**, **Accept** and **Accept and use auto mode** (a menu also offers "Accept and allow edits").
The plan opens as a fourth main surface, the **Plan view** (component `planView`), beside the transcript
like the diff view. It renders the plan's Markdown in a read-only text view, with "Select any text to
leave a comment for Claude" at the top.

**Plan comments.** Selecting text shows "Add a comment" under the selection. A comment marks its text and
is listed in the card. **Revise…** denies `ExitPlanMode` with the comments (and an optional note typed in
the card), in the desktop app's format (seen in a desktop transcript, cli-facts):

```
On selected text:
> <selection, each line quoted>
<comment>
```

blocks separated by a blank line, then the note. Claude keeps planning and proposes again. **Accept**
allows it (the CLI switches the mode to `default`); the auto and edits variants then send
`set_permission_mode` with `auto` or `acceptEdits`. **Reject** denies with "The user rejected the plan."
and interrupts the turn, so Claude waits for the next message.

**The same for every harness** (added 2026-12-27, with Codex). `/plan`, the card, the Plan view, comments and the four answers are shared. What holds for all:

- A plan needs no request that waits: a turn may just end with it. The driver then sends the answer as the next message.
- Nothing is written unasked while it plans, even if the harness's own plan mode would allow it.
- A plan stays until it's answered or the user writes something else. If the harness can still take the answer after a restart, it's there again.

- **Accept** goes back to the mode the Session had before it planned, Manual if that isn't known. This replaces "the CLI switches the mode to `default`" above. The
  other buttons are only there for modes that give the agent more room than that (Accept and use auto mode, Accept and allow edits).

What differs: Codex has no Accept edits mode, isn't told of a rejection, and plans from its next turn on, not in the running one. Claude Code's plan doesn't come back after a
restart, as its request ends with the process. How each harness does it is in runners.md.

## Why

@Dyqmin asked whether `/plan` was ported and wants the desktop app's plan experience: generating a plan
and commenting on it. The probe (cli-facts) showed `set_permission_mode` works headless without a model
call, and the desktop transcript showed that plan comments are the `ExitPlanMode` deny message.

## Replaces / alternatives considered

- **Running `/plan` in the terminal (terminal fallback):** it's a TUI-only command, but the plan approval
  then happens in the TUI, without comments. Rejected.
- **Plan inside the approval card only** (the previous card, 260 pt tall with a note field): too small to
  read and comment on a real plan. The card stays for the decision; reading moves to the Plan view.
- **Comments on whole blocks** (hover a paragraph): simpler in SwiftUI, but the desktop app quotes the exact
  selection. A read-only `NSTextView` gives the selection.
