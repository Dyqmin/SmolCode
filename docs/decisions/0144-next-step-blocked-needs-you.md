---
number: 0144
title: A turn that ends blocked on the user needs you; the last turn's recap is in the sidebar row's tooltip
status: accepted
date: 2026-12-09
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/product/glossary.md]
---
## Decision

The Session index keeps the last turn's next step (the desktop app's `wrap_up`, ADR 0143) for every Session, so
the sidebar can use it without opening the transcript:

- **Read in the metadata pass.** A `wrap_up` block's `recap` and `blocked` ride on its `BlockHead`
  (`NextStepHead`, from `NextSteps.head`), so the index needs no full decode. The call's result isn't read: a call
  the desktop app turned down ("Not shown") counts until Claude's retry replaces it.
- **Stored per Session:** `session.nextStepRecap` and `session.nextStepBlocked`, set by the last main-thread
  `wrap_up` and cleared by the next real prompt. Migration `v19-next-step` adds them without a re-read.
- **Blocked needs you.** `AppModel.attention(of:)` gives **needs you** to a Session whose last turn ended blocked
  (`SidebarSnapshot.blocked`, every Workspace), unless a turn is running. It interrupts like an approval would
  (dot, ⌘J, the sound and notification of a Session newly needing you), until the user sends anything. Closing
  the card doesn't clear it. A blocked turn is over, so it doesn't count as a live turn
  (`AppModel.isTurnLive`: running, or waiting on an approval or question mid-turn), and its card shows.
- **The recap is in the row's tooltip**, under the Attention state and the time. The row stays one line (ADR 0108).

## Why

`blocked` means the agent stopped and can't go on without the user: the same as a waiting approval, which is
what "needs you" is for. It's rare (4% of `wrap_up` calls), so it doesn't cry wolf. The recap is the desktop
app's status line for a Session; our row has no second line, so the tooltip is the calm place for it.

No re-read: older Sessions left blocked would all start asking for attention at once. They fill in as they
change.

## Limits

- Only Sessions the desktop app ran carry `wrap_up` until this app serves its own (ADR 0142).
- A recap-only turn (no card) still shows its recap in the tooltip; that's the desktop app's use of it too.
