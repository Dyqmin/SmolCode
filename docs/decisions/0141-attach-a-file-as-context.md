---
number: 0141
title: Attach as Context on a file in the tree, an @ mention shown as its icon and name; file links in replies open in the Files panel
status: accepted
date: 2026-12-09
decided-by: "@Dyqmin"
affects: [docs/architecture/files.md, docs/product/visual-design.md, docs/product/glossary.md, docs/architecture/cli-facts.md]
---
## Decision

Like the desktop app, a file in the Files panel's tree can go with the next message:

- **Starting:** right-click a file ▸ **Attach as Context**, first in the menu (only with a Session selected). Its
  path, relative to the Session's folder, goes into the composer as `@path ` and the composer takes the keyboard.
- **Format:** the desktop app's, seen in a transcript (CLI 2.1.337): a plain `@relative/path` in the message text,
  the CLI's own file mention. Nothing new is parsed on reading.
- **The composer:** an `@path` naming a file that exists (relative to the Session's folder, or absolute) is drawn
  as a token: the file-type icon and the file name only, in the accent color on an accent wash like a command's
  Chip, the full path as its tooltip. Clicking it opens the file in the Files panel (in its default app when it
  is outside the folder). The token is an `NSTextAttachment`; the field's text is still the plain message, and
  copy gives `@path` back. Mentions become tokens when text is put in the field (Attach as Context, the + button,
  history, prefill), not while typing.
- **The sent prompt:** the bubble draws the same mentions as the same token (icon and name, see Interaction) that
  opens the file (`PromptTextView`). A mention counts wherever the `@` is (`this file@path` was
  read by Claude too) as long as it names a file; punctuation right after the path stays text.
- **Links in replies:** Claude links files as Markdown, `[routes.ts](libs/…/routes.ts)`, the path relative to the
  Session's folder or absolute, maybe with `#L12`. A click on one that names a file in the folder opens it in
  the Files panel (at the line); a folder in it is revealed in Finder. Web links and paths outside the folder go
  to the system as before.

- **Interaction** (the token in the composer and in a sent prompt): the pointer is a hand over it and its wash
  deepens; the full path and "Click to open" are its tooltip. A click that doesn't move opens the file; a drag
  that starts on it selects text like anywhere else; a double-click selects it like a word. Right-click puts the
  file's items first: Open, Reveal in Finder, Copy Path, Copy Relative Path (a reply's file link gets them too).
  Copy gives each token as its `@path`, plain text only, so a paste keeps the real path. The sent prompt's
  message is read-only AppKit text (`PromptTextView`) for this, not SwiftUI `Text`, which can't change the pointer
  over part of it or what is copied. Replies keep plain links, no icon.

## Why

Pointing Claude at a whole file is the commonest context; the tree is where you find it. The desktop app shows
the path, which is long in a deep tree; the name and its icon are enough to recognize it, and the tooltip and a
click give the rest.

## Replaces / alternatives considered

- **A chip above the composer** (like an Excerpt): the mention is part of the sentence ("look at @x and…"), so it
  stays where it was put in the text.
- **The whole path, as the desktop app does:** wraps the field for a deep file.
- **Tokens while typing:** turning `@…` into a token mid-word would fight the typing.
- **The full path in the bubble:** as long as in the field.
- **⌘-click to open:** hides the action; a click that doesn't drag already leaves selection free.
- **A preview of the file on hover:** pulls at attention; Quick Look could come later.
- **Icons on reply links:** a list of linked files gets busy, and it's Claude's prose, not your attachment.
