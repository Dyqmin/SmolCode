---
number: 0020
title: Docs structure product / architecture / ADRs, kept in sync via "affects"
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [CLAUDE.md]
---
## Decision

- `docs/product/`: what we build and why; glossary terms are binding in docs and code.
- `docs/architecture/`: how the system works now.
- `docs/decisions/`: one ADR per decision with front matter (number, title, status, date, decided-by,
  affects). `INDEX.md` is generated from front matter.
- A change that only extends or refines a decision goes into its ADR, dated, and an ADR that was only that is folded into its parent and
  deleted (added 2026-12-28, @Dyqmin: too many ADRs repeated or trimmed an earlier one). Git keeps the history, and the parent the old number.
- When a choice is made or reversed: add an ADR (supersede, never rewrite old ones), update every doc listed
  under `affects` in the same change, and update `INDEX.md`. `scripts/check-docs` validates front matter,
  the index and relative links.

## Why

Both humans and agents work on the code; docs must stay current and decisions traceable.

## Replaces / alternatives considered

- **Single README / wiki**: rejected; drifts and mixes "what" with "why".
- **Editing ADRs in place** when a decision is reversed: rejected; loses history.
