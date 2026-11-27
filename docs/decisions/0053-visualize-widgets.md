---
number: 0053
title: Visuals from the desktop app's visualize tool render inline in a sandboxed web view
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/read-model.md, docs/architecture/cli-facts.md, docs/product/glossary.md]
---
## Decision

A `mcp__visualize__show_widget` call is a **Visual**: its own transcript row ("Made a visual") after the
step group, drawing `input.widget_code` (SVG or an HTML fragment). `mcp__visualize__read_me` reads as "read
visual guidelines" in the step summary.

- Drawn in a `WKWebView` per visible row with our own implementation of the host contract the tool's
  guidelines document: the nine color ramps with their light and dark stops, the `t`/`ts`/`th`/`box`/`node`/
  `arr`/`leader` classes, the CSS variables (`--text-*`, `--surface-*`, `--border-*`, …), Tabler icons,
  `sendPrompt()` and `openLink()`.
- Sandbox: non-persistent website data, JavaScript on (interactive widgets need it), network limited by CSP to
  the guidelines' CDN allowlist, only the widget page loads; links open in the browser after a confirmation.
- `sendPrompt(text)` puts the text into the composer; the user sends it.
- SVG sizes from its viewBox (measured synchronously); HTML reports its height and the row re-measures. Off-
  screen measurement draws a placeholder, not a web view. Zero processes.

## Why

@Dyqmin: in a Session the desktop app drew a state-machine diagram that our transcript showed only as "Used
show_widget (visualize)".

## Limits

- The look is ours, built from the documented palette and rules; it won't be pixel-identical to the
  desktop app's.
- `sendPrompt` doesn't send by itself, unlike the desktop app: a widget shouldn't talk to Claude without the
  user seeing the text first.
