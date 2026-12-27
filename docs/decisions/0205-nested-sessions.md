---
number: 0205
title: Claude can start nested Sessions - at once, or through a card - and gets their reports back
status: accepted
date: 2026-12-24
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/read-model.md, docs/architecture/workspaces.md, docs/architecture/process-lifecycle.md, docs/architecture/cli-facts.md, docs/product/glossary.md, docs/product/roadmap.md, docs/product/visual-design.md, docs/architecture/codex-facts.md]
---
## Decision

Two App tools, `start_session` and `dismiss_task` (group `session`), ported from the desktop app's `ccd_session`.

- **Three ways to start.** `user_asked` starts at once. `offer` shows "Start this in its own Session?" and keeps the call
  open until New Session or Do it here; Claude then writes the brief in a second call. `own_initiative` shows a Suggested
  task card and returns at once; the card lives a week. At most three suggestions a turn.
- **Where it works:** the parent's folder; a new worktree (ADR 0204) when Claude asks for one or the user switches it on. The
  card says which, and warns when the parent is still working in the same folder.
- **Options** on both cards: worktree, model, effort, permissions; each starts as the parent's. Claude may only pick at or
  below the parent's; the user may pick anything.
- **The app keeps the link** (`nested_session`, in the index database): the JSONL has none. A child gets its task's title as its
  name (ADR 0187), its parent's Section and Account, and is listed under the parent in the sidebar, one level deep.
- **In the transcript** a call is one row whose look follows the app's record: card, child row (what it does now, model,
  Attention dot; a click opens it), or one dim line. A child's first row says "Started by Claude from <parent>" over its task.
- **Reports:** when a child's turn ends, a note with its recap, last message, folder and branch goes to the parent. The turn the
  app gave the child wakes an idle parent once no other child works. Notes from a turn the user drove or stopped, and what
  the user did with a card, go hidden with the user's next message. They're kept across restarts (`nested_note`).
- **No wake** while the parent waits for the user's answer, after a turn that was stopped or failed, while it runs in a
  terminal, or after five note turns in a row without the user.
- **Four busy processes:** the child shows "Waiting to start" and starts by itself. Nothing starts by itself at launch: a child
  still waiting when the app quit is a card again.
- **An open offer needs the user** (Attention), and ⌘↩ / Esc answer it from an empty message field.
- **No time limit on an open call:** `CLAUDE_CODE_SDK_MCP_TOOL_IDLE_TIMEOUT=0` for headless Sessions, and a week as the server's
  `timeout`. When the CLI gives up on a call anyway, or the turn is stopped, the card closes.
- Settings has a switch, on by default.

**"Don't ask again"** (added 2026-12-24, was ADR 0210):

- The offer card has a **"Don't ask again"** menu: Always start a new Session, Always do it here. A choice answers this card
  and every later offer, in all Sessions. Settings has the same choice, with Ask each time.
- Without a card the call returns at once. The result tells Claude that no card was shown and why, and what to do next: write
  the brief, or do the task here. A new Session then starts with the parent's options and the folder Claude asked for.
- It's read at each offer, so a change counts at once, also in running Sessions.
- **Only offers.** Suggested tasks are Claude's idea and always show their card; `user_asked` always starts.

**Codex** (added 2026-12-26, was ADR 0216) has the same tools, cards, reports, limits and Settings switch, also those of ADRs 0206 and 0211. What differs:

- **A nested Session has its parent's harness,** and starts with its mode, model and effort. These don't count as the user's last picks.
- **No `model` input:** nothing tells which Codex model is the cheaper one. The user can still pick any in the card's Options. An `effort` is taken
  when it's one of the parent model's, at or below the parent's; `permission_mode` is one of Codex's three, not looser than the parent's.
- **An open offer is a live row.** Codex writes a call to its file only once it's answered, so until then the card takes the place of the live call.
- **The rules for the tools together end `start_session`'s description.** Codex has no field for them, and refuses a thread whose namespace
  description is longer than 1024 characters.
- **Texts name the agent** ("Started by Codex", "Message from Codex in …"). Notes and reminders in front of the user's message are hidden for
  Codex files too.

## Different from the desktop app

- **Claude is told when a card is dismissed.** There it isn't, and it goes on calling the card "still waiting".
- **Same folder by default, also from a worktree.** There a worktree Session's children get their own.
- **A failed start stays as a card with the reason.** There a worktree that can't be made silently becomes the shared folder.
- **A report waits for the parent's running turn** instead of arriving in the middle of it. *Correction, 2026-12-27: this isn't a
  difference. The desktop app waits too; the mid-turn report seen came along with a message from the user (cli-facts).*
- **"Don't ask again" has no Settings item.** There its menu has one; ours says in the menu that Settings can change it.

## Left out

- `context: "fork"`: the brief carries what a child needs; a fork would also mix with fork families. Added later (ADR 0211).
- `cwd`, `source_branch`, `branch_name`, `preset`, `host`, `environment`, `repository`, `target`: no such places here.
- `wake_when_done`: a parent is woken anyway; it only covers a brief that was never sent.
- Children starting children: they don't get the tools.
- Messaging a child, answering its questions from the parent, hand-off: later, in ADRs 0206 and 0211. Plan steps (roadmap).

## Alternatives considered

- **Recognising children from the JSONL:** a brief's text doesn't name the parent.
- **The offer above the composer**, like an approval (ADR 0092): the desktop app has it in the transcript, where the row that
  replaces it stays.
- **Choosing the harness per nested Session** (Claude starts a Codex one, or the other way round): not now. It needs a choice on the card and
  rules for what the other harness's model and mode become.
- **`developerInstructions` for Codex's rules:** may replace the ones in the user's own config; not tried.
- **"Don't ask again" per Workspace or per Session:** more to look for when an offer doesn't show; one choice until someone misses more.
