---
number: 0103
title: A top bar again, an environment card, mode, model and effort under the field, plan usage in the sidebar
status: accepted
date: 2026-12-02
decided-by: "@Dyqmin"
affects: [docs/architecture/layouts.md, docs/product/visual-design.md, docs/architecture/read-model.md, docs/product/glossary.md, docs/architecture/workspaces.md, docs/product/requirements.md, docs/architecture/commands.md, docs/architecture/cli-facts.md]
---
**Changed since** (noted 2026-12-28): the top bar is split into a bar per panel (ADR 0190), the environment card is off by default (ADR 0199), Plan usage is one line per limit (ADR 0207), one menu picks the model and effort (ADR 0214), and ⇧⇥ skips Bypass (ADR 0156).

## Decision

From Dominik's update of the "Claude Code UI — minimal" design (2026-12-02). Supersedes ADR 0101's rail and
ADR 0091 (Session details); amends ADRs 0060, 0072, 0090 and 0092.

- **Top bar** (component `topBar`, full width, `TitleBar.height`, so its icon-only circles share the traffic
  lights' center line): over the sidebar the traffic lights, Show/Hide Sidebar and New Session (as wide as the sidebar column, `ToggleState.sidebarWidth`; narrower
  while it's hidden); then "folder / title" (13 pt, the folder secondary; no status pill) and the **prompt
  cache timer** (a small ring and "4m", "0:40" in amber under a minute, "–" cold); at the trailing edge the
  environment card toggle (⌘I), MCP, Terminal (⌘J) and Search (⌘K). Positions never shift. The content panel's
  header (`header`) and the rail (`sidebarRail`) are gone.
- **Usage popover** from the cache timer: context (ring, "N% used", tokens; click: the breakdown), prompt
  cache (pie, time left), Remote Control. It replaces Session details: folder and branch moved to the
  environment card, model to the field, plan limits to the sidebar.
- **Environment card** (component `environmentCard`) in a new Layout container, **`aside`**
  (`{"kind": "aside", "id", "base", "aside"}`): the card floats at the panel's top-trailing corner and the base is
  told its room (`asideInset`, `floatingInsets.trailing`) while it shows and leaves the base at least 560 pt, so
  the transcript and composer column stays centered and moves left only as far as it must to clear the card, while the transcript's scroll view
  keeps the full width and its scroller stays at the panel's edge; in a narrower window it hides. Hidden ids live in
  `ToggleState.asidesHidden`. The card shows where the Session runs (this Mac by its sharing name, "Local";
  `SessionEnvironment` is the seam for SSH hosts later), the branch (with a "worktree" pill), and **Changes
  +N −M**, which opens the changes sheet (the top bar's count is gone). Before the first prompt it holds the
  folder and branch pickers (ADR 0060's chips, moved). Nothing in terminal view.
- **Under the field**: the permission **mode** (Auto, Manual, Accept edits, Plan, Bypass permissions; a menu
  with 1–5, ⇧⇥ in the field cycles; Plan blue, Accept edits green, Bypass red), **model and effort** (a
  popover: Opus, Sonnet, Haiku, "More models" for the rest of `/model`'s list, and the CLI's five effort levels
  as one segmented control), and on the right the **context bar** ("Context ▬── 31% (1M)", click: the
  breakdown). Plan mode goes through ADR 0072's path; the plan mode chip above the field is replaced by an
  "Open plan" link while a plan waits.
- **Mode and effort reach the CLI** (cli-facts "Effort, mode and model under the field"): on a running process
  `set_permission_mode` and `apply_flag_settings {effortLevel}` (session-scoped, nothing written); otherwise
  `--permission-mode` and `--effort` at the next start. Effort is kept per Session in the app's defaults, like
  the model. Every spawn gets `--allow-dangerously-skip-permissions`, which bypasses nothing by itself but lets
  Bypass be chosen later in the same process.
- **What they show while no process runs**: the Session's last `permissionMode` and `effort`, read from the
  JSONL into the index (`session.permissionMode`, `session.effort`; migration `v13-mode-and-effort`, no
  re-read). Unknown shows "Default mode" or no effort glyph.
- **Composer field**: a + (attach files: their paths go in as `@path`, relative to the Session's folder), the
  text, the mic and Send (36 pt). Long or multi-line text takes the full width with the buttons on a row under
  it (`ComposerFieldLayout`, one layout so the text view keeps the keyboard).
- **One usage bar** (`UsageBar`, 5 pt) for context under the field, the context meter and plan usage.
- **Plan usage** card at the bottom of the sidebar: 5-hour and weekly limits as usage bars with a pace mark
  (how much of the window has passed), the reset time and "under pace" / "over pace"; a refresh button shows
  only while the reading is stale (ADR 0052).
- **New Session**: "What are we working on?" over the empty transcript.

## Why

Dominik's design update asked for: an environment card (local now, SSH later), model, effort and mode below
the prompt field, a context progress bar under it, plan usage at the bottom of the left panel, and the top bar
back with the Session and project name and the warm cache timer.

## Deviations (review-notes)

- Five effort levels (the CLI has `xhigh`), not the design's four.
- The design's plan name ("Max") isn't shown: nothing the app reads carries it.
- The mode list starts at "Default mode" when neither the CLI nor the JSONL says which mode applies (the
  user's `defaultMode` setting decides; the app doesn't read settings files).
