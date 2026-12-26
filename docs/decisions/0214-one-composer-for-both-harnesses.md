---
number: 0214
title: Codex Sessions use the same composer, with modes, models and efforts of their own
status: proposed
date: 2026-12-26
decided-by: Claude
affects: [docs/architecture/runners.md, docs/architecture/read-model.md, docs/architecture/codex-facts.md, docs/product/roadmap.md]
---
## Decision

Builds on ADR 0213. A Codex Session has Claude Code's composer: the field, attachments, history, shell mode and the controls under it.
What Codex doesn't have is left out (`/` commands, the context bar); a message starting with `/` is sent as it is.

- **Picks are kept apart from Claude's** (`CodexPicks`: mode, model, effort): per Session, and the last ones for the next new Session, as in
  ADR 0156. Bypass holds only for its Session and ⇧⇥ skips it (ADR 0183).
- **They go with every turn.** A change applies from the next turn, also the mode: Codex can't change a running turn's permissions.
  The menus say so.
- **An existing Session** goes on with the model and effort of its last turn, from its file. Its mode isn't taken from the file: a
  Bypass set in a terminal would carry over unseen. It's the last pick, else Manual.
- **With nothing picked or known, no model is sent,** and Codex's config decides. The pill shows that model once Codex has run here.
- **Models and efforts come from Codex** (`model/list`, kept in the app's defaults at each start). Before the first start, the menu reads
  the copy Codex keeps, `models_cache.json`; opening the menu starts nothing. An effort the model doesn't take becomes its default.
- **Images are sent as `data:` URLs**, so the Session's file holds them. A path would point at a file that can be gone later.
- **An MCP tool call that asks shows the approval card,** with Allow Once, Allow for This Session and Deny. "Always", which Codex
  offers too, is left out: it changes Codex's config. Other elicitations are still refused.

## Alternatives considered

- **A composer of its own for Codex:** the trial had one; everything added to the main one would have to be built twice.
- **Changing the running turn** (`turn/settings/update`): it takes a model, an effort and a reviewer, not the approval policy or the
  sandbox, so a mode would be half applied.
- **Starting Codex to fill the menu:** viewing starts no process (ADR 0003).
