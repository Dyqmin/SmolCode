---
number: 0118
title: Find in Files searches the Session's folder with ripgrep, in a dialog of matching lines and a preview
status: accepted
date: 2026-12-05
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/glossary.md, docs/product/visual-design.md, docs/product/review-notes.md, docs/architecture/files.md, docs/architecture/overview.md]
---
## Decision

**Find in Files** (Session ▸ Find in Files…, ⌘⇧F, or the 🔍 button in the Files panel's header) searches the text
of the selected Session's folder, like JetBrains' Find in Files and Zed's project search. It replaces the
"`?` in the filter" content search ADR 0112 planned.

- **A dialog, like Session search:** the field (chrome mono, `type.ui`) with Match Case, Words and Regex as chrome toggles
  (⌥⌘C, ⌥⌘W, ⌥⌘X, as in Zed; remembered) and a count ("120 matches in 14 files", "2,000+" when it stopped); a
  list of matching lines, one row each (JetBrains' flat list: the line with its matches washed, the file and line
  number on the trailing side); under it the highlighted line's file in the Files panel's code view, scrolled to
  the line, every match in the file washed and the current one stronger. ↑↓ (and page keys) move, ↵ or a double
  click opens the file in the Files panel at that line (opening the panel if it was closed), esc closes.
- **ripgrep** does the searching: one `rg --json` process per query, started 120 ms after typing stops, its
  matches streamed in and shown sorted by path, then line. A new query or closing the dialog stops it. At most
  2,000 matching lines (200 a file), then the process is stopped. It searches what the tree shows: ignored files
  stay out, hidden ones are in, `.git`, `node_modules` and the walk's other skipped folders are skipped, and files
  over the viewer's 1 MB are skipped. `--no-config`, so a user's `RIPGREP_CONFIG_PATH` can't change the output.
- **ripgrep is never bundled** (settled 2026-12-07, was ADR 0119). `rg` is found on `PATH`, then in Homebrew's and the usual install folders; without it
  the dialog says to install it (`brew install ripgrep`).
- The last query is kept for the next time the dialog opens, in this run.
- **One bar for both search dialogs** (2026-12-07, was ADRs 0119 and 0121), `SearchDialogBar`: the magnifier, the field and its trailing controls,
  `controls.bar + spacing.m` tall (44 pt; was 64). Both fields are `type.ui` (13 pt), Session search's in the chrome font; 15 pt was too large in it.
- **Rows are syntax-coloured** (2026-12-07, was ADR 0119): each visible row's line is highlighted on its own, off the main
  thread, when the row appears (only visible rows exist). A matched run takes the text colour on its wash, in
  the rows and in the preview, since a syntax colour on the wash can be unreadable (a string's red on yellow).

## Why

- Dominik asked for JetBrains-style search across files, reachable from a Session as well as the Files panel,
  opening the chosen file in the panel, powered by ripgrep.
- ripgrep is fast, honours `.gitignore` itself, and `--json` gives each match's byte offsets, so rows and the
  preview can mark the exact matches. Streaming shows the first results while a large repo is still searched.
- A process per query is in the spirit of ADR 0112's `git` runs: short, only while the dialog is open.
- Dominik found the bars too tall in both dialogs, and the plain rows flat next to the coloured preview.

## Replaces / alternatives considered

- **`git grep`:** only inside git, no match offsets in its output (marks would have to be found again in Swift),
  and untracked files need extra flags. Not kept as a fallback for now (one engine, one set of rules).
- **Bundling ripgrep:** ~5 MB in the app and a binary to keep updated; the CLI's own copy isn't a stable path. Sessions may later run over SSH:
  search would then run `rg` on the remote machine, where a bundled one wouldn't be (decided by @Dyqmin).
- **Results grouped by file (Zed):** nicer for many hits in one file, but row-by-row keyboard movement and the
  JetBrains look Dominik showed first are simpler with a flat list.
- **Colouring a row from its whole file's highlight** (exact inside multi-line strings and comments): reading
  and highlighting every matched file to colour one line each is far more work; a line on its own is right
  almost always.
