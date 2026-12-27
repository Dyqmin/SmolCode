---
number: 0143
title: The desktop app's wrap_up shows as a Next step card at the end of the last turn, an earlier one as a collapsed row; an answer is sent as the next prompt
status: accepted
date: 2026-12-09
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/read-model.md, docs/architecture/cli-facts.md, docs/product/glossary.md, docs/product/visual-design.md]
---
## Decision

The desktop app's `mcp__ccd_turn__wrap_up` call, which we hid until now, shows as a **Next step** card: the
read-side half of ADR 0142, built before the app serves any tool of its own.

- **Row:** the call closes the step group and becomes a `.nextStep` row (`TranscriptRow.nextStep`), like a
  question. It isn't a step any more. `TranscriptModel.publish` takes the last turn's last one out of its place (the step
  groups around it stay one group, as around a left-out Task list) and shows it **as a card, the transcript's last row**, after the closing message, once the turn is over (not while `turnLive`).
- **An earlier turn's** (2026-12-10, was ADR 0148; first it was left out) stays where it was, as a **collapsed disclosure row**: the question (or
  "Recap" when it had none) as the title, opening to the recap and the answers it offered, as a plain list with nothing to click
  (`PastNextStepView`). One that draws no card leaves no row; that's decoded once per row and remembered.
- **Only a card the desktop app would draw** (`NextSteps.card`): one with a question or answers. A recap alone
  draws none (the desktop app then uses the recap as the Session's status). A call whose result starts
  "Not shown" (the desktop app refused it, and Claude called again) or that failed draws none. The result is read
  fresh at publish, not from the row cache, since it can arrive after the call.
- **Drawn** (`NextStepCard`) like the desktop app's box: a hairline outline (no fill), radius `bubble`, no
  caption except "Waiting for your answer" when `blocked`. The recap is in secondary reply text and the question
  in regular reply text. Then come the answers, as `.washProminent` (the agent's pick, first, with a `⌘↩` key cap)
  and `.wash` buttons. We keep our accent for the pick where the desktop app uses a light button.
- **A close button** (top corner) hides the card. `TranscriptModel` remembers the closed card's row for the open
  transcript only, and a later turn's card shows again.
- **⌘↩ on an empty composer sends the first answer**, like the desktop app. So does the send button on an empty
  field with nothing attached. Return alone does not, so an empty Return never sends by accident. The composer
  owns the shortcut (it already holds ⌘↩), and the card only shows the key cap.
- **A click sends the answer's label as the next prompt** (`AppModel.send`, the composer's path; quotes and
  comments waiting in the composer stay there). That's what the desktop app does (in real data the prompt after
  a click is exactly the label). The buttons go inert after one click; the card goes as the turn starts.
- **The desktop app's own actions** (`commit`, `create_pr`, `merge`, `fix_ci`, `address_comments`,
  `resolve_conflicts`, `verify`) carry no label: we show a fixed one ("Commit", "Create PR", …) and send it, so
  Claude does the work. `archive` and `new_session` act on the desktop app itself: left out.
- The card stands outside the reply group: the reply's action bar stays on the closing message, and the card
  has none.

## Why

@Dyqmin chose this as step 1 of the App tools work (ADR 0142): `wrap_up` is in about 550 real desktop turns
here, 62% of them with a question and answers, and we showed none of it. It needs no process and no CLI change,
it builds the card that our own `wrap_up` will reuse, and it lets the card be judged on real Sessions first.

Only the last turn's shows as a card because it is a *next* step: once the user has answered or typed something else, the question is settled.
An earlier one keeps its row, as in the desktop app: without it, the user's next message ("Amend and force-push") read as a reply to nothing.

## Limits

- Not done here: `blocked` and the recap in the sidebar came next, in ADR 0144.
- The card shows only once the turn ends, so it never sits above a reply still streaming in.
- We don't know how the desktop app itself draws the box (its code isn't in its web cache); the card follows
  the tool's own description of it.

## Replaces / alternatives considered

- **A card in every turn**, also an inert one: rejected, the same weight as the live card for something already decided; it repeats the closing
  message turn after turn.
- **A click fills the composer** (like a Visual's `sendPrompt`, ADR 0053): rejected. A Visual is model-written
  code; an answer is a visible label the user picks, and sending it is what the desktop app does.
- **Keeping `wrap_up` as a hidden step**: it was; the question and its answers were lost.
