---
number: 0072
title: /plan switches the Session to plan mode over the control channel; a proposed plan opens beside the transcript and takes comments on selected text
status: proposed
date: 2026-11-29
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/commands.md, docs/architecture/cli-facts.md, docs/architecture/layouts.md, docs/product/glossary.md, docs/product/visual-design.md]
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
