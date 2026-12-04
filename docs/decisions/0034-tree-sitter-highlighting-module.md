---
number: 0034
title: Syntax highlighting in a Highlighting module with a starter set of tree-sitter grammars
status: superseded by 0111
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/overview.md, docs/product/visual-design.md, docs/product/roadmap.md]
---
## Decision

- A new module, `Highlighting`, wraps SwiftTreeSitter (ChimeHQ, 0.25) and seven grammars: Swift, Python,
  JavaScript, TypeScript, TSX, JSON, Bash. It's pure (text in, highlight spans out) and AppUI turns spans
  into colors with system colors (`SyntaxPalette`).
- The grammars' `highlights.scm` files are copied into the module's resources (MIT notices in
  `QUERIES-LICENSES.txt`) and loaded with `Bundle.module`. TypeScript and TSX use JavaScript's queries plus
  their own, as the grammar repos intend.
- Version pins, because of build problems in newer releases: `tree-sitter-swift` at
  `0.7.4-with-generated-files` (plain tags ship no generated parser), `tree-sitter-python` 0.23.x and
  `tree-sitter-javascript` 0.23.x (0.25 drops the external scanner from the build: the manifest tests for
  `src/scanner.c` with a relative path).
- Code blocks are highlighted when the Markdown is parsed (with the row's decoded content); diffs highlight
  each snippet whole, off the main thread. Text over 200,000 UTF-16 units stays plain.

## Why

- Requirements call for tree-sitter, not JavaScriptCore highlighters. A separate module keeps the C
  grammars and their build quirks out of AppUI.
- SwiftTreeSitter's own query lookup searches bundle paths that differ between the app, Xcode tests and
  `swift test`; vendored queries load the same way everywhere.

## Replaces / alternatives considered

- **Each grammar package's own query bundle**: works in the app, fails under `swift test`.
- **The latest grammar releases**: don't link (Python, JavaScript) or don't build (Swift), see above.
- **More languages now** (Go, Rust, Ruby, CSS, HTML, YAML, Markdown): each is one package and one query file;
  add them when needed.
