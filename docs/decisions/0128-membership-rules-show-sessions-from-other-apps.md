---
number: 0128
title: A Workspace's membership rule; "Show Sessions from other apps" adds the Sessions in its folders, per Workspace
status: accepted
date: 2026-12-08
decided-by: "@Dyqmin"
affects: [docs/architecture/workspaces.md, docs/product/glossary.md, docs/product/requirements.md]
---
## Decision

Amends ADR 0049, which stays the default. How Sessions get into a Workspace is the Workspace's **membership
rule**, stored by id in `workspace.membership`. In code it's the Strategy pattern: a `MembershipRule` protocol,
one type per rule, and a registry (`MembershipRules.all`, SessionIndex):

- **`chosen`** (`ChosenSessions`, default, ADR 0049): Sessions started in the app, imported, or moved.
- **`folders`** (`SessionsInFolders`), the Workspace editor's opt-in toggle **Show Sessions from other apps**: also every Session whose
  folder is inside one of the Workspace's repo Sections, the terminal's and the desktop app's. It goes into the
  deepest repo Section that contains it. Scripted runs (`sdk-*` entrypoints) aren't added; Session search still
  finds them.

What a rule adds is **computed when read, never stored**: one `membership` SQL clause (`Membership.with`) merges
the assignments with each rule's candidates, and every reader uses it (sidebar, Workspace counts, Unsorted,
Session search, `assignment(of:)`). Turning the toggle off or removing a folder takes those Sessions out again,
with no migration. Rules:

- An assignment always wins over a rule. Moving a Session into a Section assigns it there.
- **Remove from Workspace** also records an exclusion (`session_exclusion`, migration `v18-membership-rules`), so
  the rule doesn't add it back; importing or moving it clears the exclusion.
- A Session several syncing Workspaces could claim goes to the deepest folder, then the first Workspace in the
  Workspace menu. A Session is in at most one Workspace, as before.
- No Account filter: a Session of another Account in the folder shows, and its Session card names its Account
  (ADR 0109).

## Why

A beta user asked for the sidebar to show every Session, not only the ones created or imported here. @Dyqmin
wants this as a Strategy from the code's side (one type per rule, room for more) and a per-Workspace opt-in setting
from the app's side, so the default stays ADR 0049's calm sidebar.

ADR 0019's folder auto-assignment wrote rows, which is why ADR 0049 had to undo them by migration and why a
Section couldn't be cleaned up. Computing the rule on read removes that problem. On @Dyqmin's index (222
Sessions, 1,340 files) the merged clause runs in about 3 ms.

## Alternatives

- **Store the rule's Sessions as assignments** (ADR 0019): rejected, see above.
- **Show every Session, also outside the Workspace's folders** (an Unsorted group again, or Sections made per
  folder): rejected; about 120 Sessions in 32 folders would have no Section, and ADR 0046 replaced the
  Unsorted group with Session search.
- **One global setting**: rejected; @Dyqmin wants it per Workspace.

## Known costs

- In a syncing Workspace, Sessions running in a terminal show their working state and Attention, also as dots
  on the Workspace card, and move to the top as they're active.
- Folders are compared as stored (the cwd from the JSONL against the normalized repo path), so a Session whose cwd
  goes through a symlink to the repo isn't matched. Desktop-app worktrees outside the repo folder aren't
  matched either.
