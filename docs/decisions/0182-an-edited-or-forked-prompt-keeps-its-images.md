---
number: 0182
title: Editing, rewinding to or forking from a prompt keeps its images
status: accepted
date: 2026-12-22
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/product/glossary.md]
---
## Decision

Amends ADR 0170, where an edit resent the text only and a rewind or a fork brought back only the text.

- **Edit:** the prompt's images are sent again with the new text. They show above the editor, as before; the text may
  be empty when there are images. If one can't be read, the edit stops before anything is rewound and says so.
- **Rewind and Fork from a prompt:** its images go back to the composer with its text, where each can be removed. An
  image already waiting there isn't added twice (a rewind undone and made again).
- The full images are read again from the prompt's line in the transcript, once per line, off the main thread
  (`ShownImage.originals`); rows still keep thumbnails only.

## Why

The images were dropped without a word, so Claude answered an edited prompt about a screenshot it no longer saw.

## Alternatives considered

- **A × on each image in the editor:** more to build; Rewind already puts the message in the composer, where images
  can be removed and added.
