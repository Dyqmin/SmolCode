---
number: 0028
title: Headless approvals, questions and interrupts use the stream-json control channel
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/cli-facts.md, docs/product/roadmap.md]
---
## Decision

The headless Runner talks to `claude -p` over one channel, the stream-json control messages on
stdin/stdout, the same protocol the official Agent SDK uses:

- **Approvals:** spawn with `--permission-prompt-tool stdio`. The CLI sends
  `control_request {subtype: "can_use_tool", tool_name, input, description, permission_suggestions,
  tool_use_id}` and waits. The app answers with
  `control_response {behavior: "allow", updatedInput}` or `{behavior: "deny", message}`.
  "This session" and "always" scopes map to `permission_suggestions`.
- **Questions (AskUserQuestion) and plan approval (ExitPlanMode)** arrive the same way with
  `requires_user_interaction: true`. Answers go back in `updatedInput.answers` (a question → answer map).
  The app shows them as inline cards in the "needs you" flow.
- **Interrupt:** `control_request {subtype: "interrupt"}`. It aborts the turn and the process stays alive
  for the next turn. **SIGINT is not used for headless**: it ends the whole process. SIGINT stays the
  interrupt for the terminal Strategy.

This amends ADR 0008 (approvals were planned via an MCP tool provided by the app, or a PreToolUse hook)
and the `SessionRunner.interrupt()` contract ("SIGINT to the process group"). The rest of ADR 0008 stands.

## Why

Verified in step 0 against CLI 2.1.332 (details in [cli-facts](../architecture/cli-facts.md)):
- Without `--permission-prompt-tool stdio`, the CLI silently denies any tool needing permission
  (`system/permission_denied`). With it, the request/response round trip works for allow and deny.
- An `allow` for AskUserQuestion without `answers` makes the CLI report "The user did not answer".
- SIGINT mid-turn or when idle makes the process emit a result and exit. The control interrupt keeps it
  alive and the next turn works.

One channel means no MCP server to ship and no hook process for headless Sessions.

## Replaces / alternatives considered

- **An MCP permission tool provided by the app**: rejected. It's more moving parts for the same result.
- **A PreToolUse hook for approvals**: kept only as the fallback if `stdio` stops being accepted.
- **SIGINT for headless interrupts**: rejected. It kills the process.
