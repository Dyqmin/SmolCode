---
number: 0148
title: An earlier turn's next step stays in its place as a collapsed row
status: accepted
date: 2026-12-10
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/read-model.md, docs/product/glossary.md, docs/product/visual-design.md]
---
## Decision

Refines ADR 0143, which showed only the last turn's next step and left every earlier one out. A next step
before the transcript's last prompt now stays where it was, as a **collapsed disclosure row**: the question
(or "Recap" when it had none) as the title, opening to the recap and the answers it offered, as a plain list
with nothing to click (`PastNextStepView`). One that draws no card (`NextSteps.card` nil: a recap alone, a
refused or failed call) leaves no row, as before; that's decoded once per row and remembered.

The last turn's next step is unchanged: the card at the end of the transcript.

## Why

The desktop app keeps earlier wrap-ups as exactly this row. Without it, the user's next message ("Amend and
force-push") read as a reply to nothing: the question that it answered was gone.

## Alternatives considered

- **Keep the full card, inert:** the same weight as the live card for something already decided; the desktop
  app collapses it.
