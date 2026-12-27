---
number: 0092
title: Approvals wait above the composer; the composer and the transcript's chrome take the design's shapes
status: accepted
date: 2026-12-01
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md, docs/product/principles.md, docs/product/review-notes.md]
---
**Changed since** (noted 2026-12-28): the composer is an opaque field in ink (ADR 0100), and tool runs are plain text rows, not pills (ADR 0155).

## Decision

Part of the redesign after the "Claude Code UI — minimal" design.

- **Approvals above the composer.** The first approval a Session waits for (`pendingRequests.first`) shows as
  its approval card directly above the composer's field (`PendingApprovalCard`), on an opaque content-colored
  surface with a soft shadow, instead of as the transcript's last row. Same card, same buttons and keys (plans
  too). Side chats keep theirs inline in their panel. Still never a modal dialog.
- **Composer:** `radius.panel` (28) corners, `spacing.l` leading padding, Send and Stop as
  `controls.composerSend` (34) circles; the placeholder says "Message Claude — / for commands, ⌃R for
  history". The command Picker and prompt history open as wide as the composer.
- **Prompt bubbles** are rounded `bubble + xs` with a small (`radius.small`) bottom-trailing corner toward
  the speaker.
- **Tool runs and Thinking** are pills: a faint capsule, the symbol in a filled accent circle (red for errors),
  the summary and the chevron.

Reply text keeps ADRs 0040, 0082–0085 and 0087.

## Why

Dominik chose the design. With the card above the composer, Allow no longer removes a 243 pt row from the
transcript (review-notes, 2026-11-30: the open "Allow removes the approval card at once" item): the card's
space was never part of the scrolled content.

## Consequences

- Only one approval shows at a time; the next appears when it's answered (the CLI asks one at a time anyway).
- A tall approval card (a long plan) covers more of the transcript's end; the transcript is inset by the
  composer's height, as before, so nothing is hidden under it.
