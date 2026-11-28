---
number: 0064
title: Remote Control for Sessions, through the hidden headless control request, kept alive while on
status: proposed
date: 2026-11-28
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/cli-facts.md, docs/architecture/runners.md, docs/architecture/process-lifecycle.md, docs/product/glossary.md, docs/product/review-notes.md]
---
## Decision

**Session ▸ Turn On Remote Control** lets a Session that runs on this Mac be continued from claude.ai/code or
the Claude phone app, like the desktop app's Remote Control.

- **Headless:** the hidden `remote_control` control request (probed, cli-facts "Remote Control"). Its reply
  gives the claude.ai link; `bridge_state` lines give the link's state.
- **Terminal:** `--remote-control` on the TUI's launch while it's on (the documented flag).
- **The Remote Control card** under the Session card shows the state, Open, Copy Link and a QR code for the
  phone; Session ▸ Open Remote Control Link works when the cards are hidden.
- **Kept alive:** a Session with Remote Control on is pinned, never timed out or evicted while idle. The
  app turns it back on after every restart of the process (rewind, MCP change, back from the terminal).
- **Approvals answered elsewhere:** `control_cancel_request` removes the approval card.

## Why

- @Dyqmin asked to port remote sessions and chose Remote Control (over cloud sessions).
- The probe showed `-p` supports it fully through a control request, so the main (headless) mode gets it
  without falling back to the terminal. The request is hidden, so like `--permission-prompt-tool stdio` it
  can change without notice (reported to @Dyqmin).
- Remote Control ends with the process, so the idle timeout would silently cut a phone off; pinning is the
  only way to keep the promise.

## Replaces / alternatives considered

- **Terminal only** (`--remote-control`): documented, but headless Sessions would lose the native UI to get it.
- **Cloud sessions** (`claude --cloud`): the transcript isn't on this Mac, so the read side can't see it; a
  larger, separate project.
