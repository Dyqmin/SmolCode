---
number: 0169
title: The Files panel runs one listing at a time and ignores changes inside dependency folders
status: accepted
date: 2026-12-16
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/files.md]
---
**Changed since** (noted 2026-12-28): the tree reads the open folders from disk, not one listing of the whole folder (ADR 0203).

## Decision

- **One listing at a time:** `FilesModel.reload()` returns at once while a listing runs and asks for one more
  after it (`listingRun`, `listingAgain`), like the git list (`gitRun`, `gitAgain`). A burst of events costs at most
  two listings.
- **Changes only inside `node_modules`, `.build` or `DerivedData`** (`FileListing.skippedFolders` without `.git`), at
  any depth, neither list the folder again nor refresh git's list: the listing never shows them (git ignores
  them, the walk skips them). A change in `.git` still does, since commits and staging move the marks.

## Why

`npm ci` in a large repository (55,000 listed files; `git ls-files` takes ~5 s) while its Files panel was open drove the app
to ~600% CPU for over 20 minutes. FSEvents arrived every second, and each started a new, uncancellable listing.
About 160 `git` processes ran at once; the ones that failed under that load fell back to walking the whole tree,
up to 50,000 files each.
