---
number: 0197
title: The side pane opens plain terminals, a tab each, that belong to their Session
status: accepted
date: 2026-12-23
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/layouts.md, docs/architecture/process-lifecycle.md, docs/architecture/runners.md, docs/product/glossary.md, docs/product/visual-design.md]
---
## Decision

Builds on ADR 0194.

- **A Terminal tab is a plain shell**: the user's login shell in the Session's folder, with the Session's Account
  (`CLAUDE_CONFIG_DIR`), so a `claude` typed there uses the same login. It isn't a Strategy: "Open in Terminal" (⌘J) still continues the
  Session itself in the TUI.
- **Each terminal is a pane tab** ("Terminal", "Terminal 2"), kept per Session as side chats are. + and Session ▸ New Terminal start one;
  **⇧⌘T** shows the Session's terminal, starting the first, or closes the pane when it's showing.
- **A shell starts only from a click or a shortcut.** A Session without one shows a button, also when the Terminal tab comes back
  after a launch. Terminals aren't remembered between launches.
- **It goes on while hidden**: behind another tab, with the pane closed, with another Session chosen. The app owns the terminal's view, as a
  Runner does. Closing its tab ends it (SIGHUP, then the group), and asks first when a program runs in it. `exit` closes the tab. Quitting
  the app ends all of them, without asking.
- **It takes the keyboard only when asked for**, and gives it up when it stops showing.
- **No idle timeout, and not counted in the concurrency limit**: those are about `claude`. The Marker, the Ledger and the reaper apply.
- Scrollback is 5,000 lines: no transcript keeps what a shell printed.

## Why

@Dyqmin wants a terminal beside the chat, to run something without leaving the Session. ⇧⌘T rather than the usual ⌃`: a focused
terminal gets every Ctrl key (principles.md), so ⌃` couldn't close it.

## What it costs

- A forgotten shell stays until its tab, or the app, is closed.
- A new Session left before its first prompt can't be opened again, so its terminals end, with whatever runs in them.
- A worktree with an open terminal can't be removed until the tab is closed.

## Alternatives considered

- **Terminals shared by all Sessions:** a tab would show another Session's folder.
- **One terminal per Session:** a dev server would take the only one.
- **Starting a shell whenever the tab shows:** choosing Sessions would spawn processes (principle 1).
- **Naming tabs by the terminal's title:** shells rewrite it at every command, so the bar would keep moving.
