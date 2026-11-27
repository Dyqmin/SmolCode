---
number: 0056
title: The status strip is a panel as wide as the text bar, flush with the window's bottom edge
status: superseded by 0057
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/read-model.md]
---
## Decision

Supersedes ADR 0055. Under the text bar, the Status strip sits in a panel (`StatusPanel`) exactly as wide as
the text bar and flush with the window's bottom edge: glass rounded only at the top, square at the bottom.
A new Session's folder chip is on its left, the readouts on its right. Without readouts or a chip there is
no panel, and the composer keeps its usual bottom margin.

## Why

@Dyqmin: "it can take same width as the text field. and it can be stuck to the bottom edge. so it means no
rounded corners at the bottom of this panel."
