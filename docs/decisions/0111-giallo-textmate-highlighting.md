---
number: 0111
title: Syntax highlighting with giallo (TextMate grammars, in Rust) instead of tree-sitter
status: accepted
date: 2026-12-04
decided-by: Claude, accepted by "@Dyqmin"
affects: [docs/product/requirements.md, docs/product/visual-design.md, docs/product/principles.md, docs/architecture/overview.md]
---
## Decision

Supersedes [ADR 0034](0034-tree-sitter-highlighting-module.md). The `Highlighting` module keeps its API
(`CodeLanguage`, `Highlighter.spans(for:language:)` → `[HighlightSpan(range, name)]`), but the spans now come from
**giallo** ([getzola/giallo](https://github.com/getzola/giallo) 0.6.0): a Rust library that runs VS Code's TextMate
grammars with VS Code's output, using a pure-Rust regex engine (`fancy-regex`).

- **The Rust side** is a small crate in the package, `Packages/SmolCodeKit/Rust/GialloFFI`: a hand-written C
  interface (five functions in `include/giallo_ffi.h`), built as a static library. Not UniFFI or cargo-swift: the
  interface is one hot call that returns a flat span array, which UniFFI would serialize and copy.
- **Roles, not colours.** giallo doesn't expose scope names, so the only theme is a *role theme*
  (`src/roles.rs`) that paints each role (`keyword`, `string`, `type`, …) a placeholder colour; the library maps
  it back to the role name. `SyntaxPalette` (system colours) is unchanged.
- **Grammars:** tm-grammars 1.32.22 (Shiki's collection, the one giallo is built from), pinned by version and
  checksum. **Only permissively licensed grammars ship** (`grammar-policy.json`): MIT, Apache-2.0, BSD, ISC,
  MPL-2.0, and TextMate's own bundles (YAML, TOML, ERB, …; verified by hand). The GPL grammars (Ada, gnuplot,
  nginx, Org, Racket), and those without a known licence (Elixir, Sass, Apex, …), stay out: 229 of 260 ship,
  including Angular templates and control flow, Vue, Svelte and Astro. No VS Code themes ship.
- **Grammars load per language, on first use.** Each is stored zstd-compressed with the list of grammars it
  embeds; the first highlight of a language builds a small registry with just those, and keeps it. Markdown,
  Vue, Svelte, Astro, MDX and MDC load only the `core` languages they embed (16 common ones), not the 60+
  Markdown fences could name.
- **The binary:** `scripts/build-giallo` builds a universal (arm64 + x86_64) `GialloFFI.xcframework` and
  regenerates the notices; `scripts/publish-giallo N` publishes it as the zip of a GitHub prerelease
  (`giallo-ffi-N`, never "latest", not a version tag) and writes its URL and checksum into `Package.swift`.
  `Package.swift` uses a local build when one exists and the published zip otherwise, so building the app needs
  no Rust. The xcframework is never committed.
- **Licences:** giallo is EUPL-1.2, used unmodified. `Sources/Highlighting/Resources/THIRD-PARTY-NOTICES.txt`
  (generated, shipped in the app) has giallo's licence and where its source is, every linked Rust crate's licence,
  and every shipped grammar's licence and source. The README points to it.

## Why

- **Coverage.** tree-sitter's Swift packages and grammars were outdated or didn't build (ADR 0034's version
  pins), and grammars for Angular's control flow, Vue or Svelte templates weren't usable. TextMate grammars are
  what VS Code ships, maintained for every framework.
- **Measured (2026-12-04, Apple Silicon, Release):** 10,000 lines of TypeScript in about 100 ms from Swift
  (7 ms per 1,000 lines); first use of a language 2–60 ms (Markdown 86 ms). Memory per language in use:
  JSON 1 MB, Rust 2 MB, Swift 4 MB, TypeScript 6 MB, Vue 5 MB, Markdown 8 MB (`MallocLargeCache=0`). The
  Changes view over 2,000 highlighted edits settles at +27 MB (tree-sitter: +31 MB). The app binary got smaller
  (72 MB universal, was 84 MB): 229 grammars compress to 1.6 MB.
- **Per-language loading** keeps memory proportional to the languages on screen (principle: memory grows with
  what's visible). One registry with every grammar cost 25 MB at load, before any highlighting.

## Replaces / alternatives considered

- **tree-sitter (ADR 0034):** the reason for this change, see above.
- **`@pierre/diffs` in a WKWebView** (what Claude's desktop app uses; prototyped): a WebContent process of
  ~110 MB for a small file and 5.5 s to colour 10,000 lines even with web workers. Rejected for memory and latency.
- **Shiki in JavaScriptCore:** the same grammars, but a JavaScript regex engine; slower than giallo, and
  requirements kept JavaScriptCore highlighters out.
- **giallo's built-in bundle:** includes the GPL grammars and ~60 themes we don't use, and loads everything at
  once (25 MB).
- **UniFFI / cargo-swift:** fine tools, more machinery than a five-function interface needs.
- **Committing the xcframework:** an 11 MB binary that changes on every build would bloat the history.
- **Known limit:** SwiftPM caches the evaluated manifest by its text, so after building or deleting the local
  xcframework, a build can keep the other binary until the cache is refreshed (`swift package purge-cache`; in
  Xcode, Reset Package Caches). Only matters when changing the Rust side.
