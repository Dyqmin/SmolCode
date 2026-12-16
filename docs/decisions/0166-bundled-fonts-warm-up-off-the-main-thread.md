---
number: 0166
title: The bundled fonts warm up off the main thread at launch
status: accepted
date: 2026-12-16
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/layouts.md]
---
## Decision

- **`BundledFonts.warmUp()`**, called from the app delegate's `init` (before the menu and the window are built),
  registers the bundled fonts on a background queue and draws one glyph of each registered face, and of the system
  and monospaced system fonts, into a 1×1 bitmap through that thread's own `NSGraphicsContext`.
- The faces are looked up by PostScript name (`NSFont(name:size:)`), which resolves to the registered font. A font made
  from the file's own descriptor (`CTFontManagerCreateFontDescriptorsFromURL`) is a separate font: warming it left the
  main thread's first draws as slow as before.
- Registration stays lazy and lock-guarded (`registerOnce`): tests and previews, which have no app delegate, register on
  first use as before.

From process start to the window on screen, Release, no Session open, 6 alternating launches each: 455 → 410 ms
(median; 441–468 → 401–431). The warm-up runs 74–198 ms after start, done before the window's first frame (~350 ms).
CPU by the time the window shows is ~20 ms higher: faces not on screen yet are warmed too, all on a background core.

## Why

A launch profile showed ~30–45 ms on the main thread inside the window's first Core Animation commit, in Core Text:
the first draw in a registered font works out which languages it covers (`SupportsConnectedLanguage` →
`CopyDesignLanguages`, from ICU exemplar sets), and the first string drawn at all sets up AppKit's text drawing. The
window can't show until that commit ends. In a standalone test the first draws took ~64 ms in total cold, ~1 ms after
the warm-up.

## Replaces / alternatives considered

- **Warming through Core Text only (`CTLineDraw`):** leaves AppKit's own setup, ~30 ms, on the main thread.
- **Asking only for the languages (`CTFontCopySupportedLanguages`):** helps the first face of a family only (18 → 2.6 ms);
  the other faces and AppKit's setup stay.
- **Adding an OpenType `meta` table (design languages) to the font files:** would skip the computation instead of
  moving it, but changes the licensed font files and leaves AppKit's setup; not tried.
