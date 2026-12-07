---
number: 0120
title: Monospaced chrome text is JetBrains Mono instead of Geist Mono
status: accepted
date: 2026-12-07
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
## Decision

Amends ADR 0089: the default `chromeMono` font token is **JetBrains Mono** (2.304, SIL OFL 1.1), bundled in
`Layouts/Resources/Fonts` (Regular, Medium, SemiBold, the weights the app asks for) and registered for the process
like Geist. It's what diffs, the Files panel's code view, Find in Files, paths, branches, key caps, shell output
and tool commands use. Geist Mono stays bundled for the "Geist replies" preset; the classic preset keeps SF Mono;
code in replies keeps SF Mono (`replyMono`).

The standard faces are used, so code ligatures show (`!=`, `->`, `>=` drawn joined); the release's "NL" faces
(no ligatures) would be a file swap.

## Why

Dominik asked for it: it reads better as code than Geist Mono in the views that now show a lot of it (Files panel,
Find in Files).

## Replaces / alternatives considered

- **Installed-only** (the family name without bundling): it would fall back to SF Mono on Macs without it.
