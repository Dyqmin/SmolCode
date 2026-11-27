---
number: 0045
title: Rely on the undocumented claude -p features we use, and accept their risk
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/cli-facts.md, docs/product/review-notes.md]
---
## Decision

The app keeps using, with the risk accepted:

- the control requests `set_model` (`/model` while a headless process runs) and `get_context_usage` (`/context`);
- the hidden flag `--resume-session-at` ("Fork from Here", ADR 0039);
- per-Session MCP that can't include plugin servers when specific servers are chosen (strict MCP mode).

Each failure stays visible ("Couldn't switch the model", "Couldn't read the context", a failed fork launch),
and is re-checked against cli-facts whenever the CLI version changes.

## Why

Each gives a native feature the documented surface doesn't offer. If one breaks, only that feature fails,
visibly, and the terminal Strategy still covers it.

## Replaces / alternatives considered

- **Documented-only:** drop `/model` switching mid-process, `/context`, and Fork from Here.
