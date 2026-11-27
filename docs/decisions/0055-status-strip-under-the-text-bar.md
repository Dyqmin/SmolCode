---
number: 0055
title: The status strip is one line under the text bar
status: superseded by 0056
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md]
---
## Decision

Supersedes ADR 0054 (and ADR 0051's placement). The Status strip is one line under the text bar, aligned
right, with the folder chip of a new Session on the left of the same line, where the desktop app shows its
model and mode. Each item is "Label value ▬" inline (11 pt; label secondary, value primary and medium, a 28 pt
bar), in a small glass pill so the transcript scrolling under the composer doesn't collide with it. The text
bar keeps its full width.

## Why

Beside the text bar the labels were cut to "C…" and the bar lost width. @Dyqmin asked for a recommendation
and accepted this one.
