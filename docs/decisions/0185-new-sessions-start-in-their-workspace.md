---
number: 0185
title: ⌘N preselects the open Workspace's own last folder, and the folder and branch are picked on the new Session screen
status: accepted
date: 2026-12-22
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/workspaces.md]
---
**Changed since** (noted 2026-12-28): a new Session's folder and branch pickers are rows of the environment card, in the center of its screen (ADR 0199).

## Decision

- **The folder picked last is kept per Workspace** (`lastPickedFolders` in the app's defaults; No folder counts as a
  pick). Amends ADR 0047, which kept one for the whole app. With no pick in a Workspace yet: the folder picked last
  anywhere if it's one of the Workspace's, else its first Section's folder, else No folder. Without a Workspace, the
  folder picked last anywhere, as before.
- **The folder and branch pickers are on the new Session screen,** under "What are we working on?". They leave the
  environment card, where ADR 0103 had put them: one place per control. After the first prompt the card shows the
  branch as before.
- The screen's text moves up in a short window instead of running under the composer.

## Why

⌘N in one Workspace opened a draft in another Workspace's folder, and its first prompt then added that folder to the open
Workspace. The screen said to pick a folder "on the right", but the card hides behind the Files panel and in a narrow
window, which left no way to see or change where the Session would run. Found in the design audit of 2026-12-22.

## Alternatives considered

- **Pickers in both places:** two entry points for one control in the same view.
- **Keeping the card open for drafts:** it doesn't fit beside the Files panel.
