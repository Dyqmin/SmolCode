---
number: 0083
title: Reply selection is drawn around the text only, and Copy writes HTML and Markdown built from the reply's blocks
status: accepted
date: 2026-11-30
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/read-model.md]
---
## Decision

Amends ADR 0082 (the reply text itself is unchanged):

- **List markers are drawn, not text** (`.replyListMarker`, drawn by `ReplyLayoutManager` like the code
  label): bullets and numbers are never selected or copied as characters.
- **The selection is drawn around the glyphs**, line by line (`ReplyLayoutManager.selectionRects`): not
  across paragraph gaps, the space after a line's end, markers or card padding. AppKit's own full-width
  selection fill is off. Active selection uses the system's selection color, inactive the unemphasized one.
- **Copy writes two flavors** (`ReplyClipboard`), from the blocks the selection touches (every character
  carries its block's index, `.replyBlock`):
  - HTML with structure and no styling: `<p>`, `<h1>`–`<h6>`, nested `<ul>`/`<ol>` (with `start`), `<li>`,
    `<strong>`, `<em>`, `<code>`, `<s>`, `<a>`, `<blockquote>`, `<pre><code>`, `<table>` (header from the
    Markdown, rows the selection touches), `<hr>`. The app it's pasted into styles it.
  - Markdown as the plain text (`- `, `1. `, `**`, `` ` ``, fences, pipe tables).
  - No RTF: an RTF of the drawn text (bullets as `•` and a tab) would win over HTML in some apps.
  Dragging a selection out writes the same.

## Why

@Dyqmin compared with the desktop app: there, selecting a reply highlights only text (no bullets, no empty
space), and pasting into Teams keeps lists, bold and code. Ours highlighted bullets and empty space, and the
paste was AppKit's RTF: `•` plus a tab per item, code formatting lost.

## Replaces / alternatives considered

- **Keep AppKit's RTF and add HTML:** apps that prefer RTF (TextEdit, some editors) would still get the tab
  bullets.
- **Plain text without Markdown markers:** reads cleaner in a plain field, but Slack, GitHub, terminals and
  Claude itself take Markdown; the HTML flavor covers rich targets.
- Cost: VoiceOver no longer reads the bullet characters inside a reply (the row is one accessibility element
  either way).
