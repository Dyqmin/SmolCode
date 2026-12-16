---
number: 0164
title: Terminal Sessions take their Attention state from OSC 7501 program status; the injected hooks are removed
status: accepted
date: 2026-12-16
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/how-it-works.md, docs/architecture/cli-facts.md, docs/product/requirements.md, README.md]
---
## Decision

ADRs 0029 and 0030 are reversed. A terminal Session's Attention state and `RunnerState` come from the
**Program Status Protocol (OSC 7501)** that the TUI writes into its own PTY, read through SwiftTerm.

- SwiftTerm answers the TUI's feature query (`ESC ] 7501 ; ?`) and keeps the reported records. Its
  `programStatusChanged` delegate call gives `EmbeddedTerminalRunner` the **root record** (id `""`); records
  with an id (background tasks, monitors, MCP tasks) are not read. The app parses nothing itself.
- Mapping (`ProgramStatusTracker`):

  | Root record | Attention state | `RunnerState` |
  |---|---|---|
  | `working` | working | running |
  | `blocked` (any `kind`) | needs you | awaitingApproval |
  | `done`, `error` | done, not reviewed | idle |
  | `idle`, cleared or no record | idle, except that done, not reviewed stays until reviewed | idle |
  | process exit | needs you / working → idle; done, not reviewed stays | exited |

- The Session is the PTY's: no Marker lookup for attribution. A `working` or `done` record also tells the
  Runner that the JSONL exists, so a restart uses `--resume`.
- **No `--settings` hooks, no hook socket, no forwarder.** `TerminalHookSettings`, `HookListener`,
  `HookEvent` and `HookAttentionTracker` are removed. The Marker stays (process ledger, audit, reaper).
- **Required CLI: 2.1.326 or later** for terminal Sessions to show their state (OSC 7501 arrived in 2.1.295;
  2.1.326 fixed reports after idle compaction, on `--resume`, and during the folder trust dialog). An older CLI
  still runs in the terminal; its Session just shows no state. No fallback to hooks.

## Why

- A signed-in probe on 2.1.347 (cli-facts.md, "Program Status Protocol") reported every state the hooks gave,
  one report per change: working on submit, blocked with `kind=permission` or `kind=question` while a prompt is
  on screen, done at the end of a turn, idle after a denial or an interrupt, clear on `/exit`.
- It covers what the hooks couldn't: the folder trust dialog (before any hook), background tasks keeping a turn
  working (2.1.326), and a user's `disableAllHooks` or managed-hooks-only policy, which may drop hooks passed
  with `--settings` (never verified).
- It removes guessing: pending prompts matched to `PostToolUse` by tool name and input, the `Notification`
  backup 5–10 s late, clearing a denied prompt on the next `UserPromptSubmit`.
- It removes moving parts: a Unix socket per app (and its "in use" failure with a second instance), a
  `/bin/sh | nc` forwarder run by the CLI on every hook, and JSON in the TUI's command line.
- SwiftTerm already implements the protocol (spec revision 0.2 in its docs; the 0.4 draft keeps the same
  report format), so this is a delegate method, not a parser.

## Replaces / alternatives considered

- **Keep the hooks (ADRs 0029, 0030)**: superseded; more code, more guessing, blind to the trust dialog.
- **Both, OSC 7501 first and hooks as a fallback for CLIs before 2.1.326**: keeps all the code this removes,
  for CLI versions the user updates past anyway.
- **Reading the child records** (background tasks as their own rows): not needed for the Attention state; the
  root record already stays working while the turn waits on them. Can be added later from the same snapshot.
