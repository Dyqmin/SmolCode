---
number: 0110
title: Quote and Ask in Side Chat from a reply's right-click menu, sent in the desktop app's quote format
status: accepted
date: 2026-12-04
decided-by: Claude, accepted by "@Dyqmin"
affects: [docs/product/glossary.md, docs/product/visual-design.md, docs/architecture/read-model.md, docs/architecture/cli-facts.md]
---
## Decision

Text selected in a reply can be quoted, like the desktop app's selection popover ("Quote", "Ask in side chat"),
but from the **right-click menu** instead of a popover: `Quote` and `Ask in Side Chat` above Copy and Select All
(`ReplyNSTextView.menu(for:)`). They're disabled without a selection.

- **Quote** puts the selection in a chip above the composer (`QuoteChip`, × removes it); several can wait.
  The next message is sent with them in front. There is no separate "Send reply": the quote always goes
  through the composer, with a message.
- **Ask in Side Chat** opens a new side chat (ADR 0074) with the selection as a chip above its field; the
  first question forks it. In the side chat panel, Quote puts the selection on that panel's field.
- **Format: the desktop app's, as plain prompt text** (cli-facts, "Quotes in prompts"). A marker comment, the
  quote as `> ` lines, a blank line, then the message: `<!-- reply N -->` (numbered from 1) in the Session,
  `<!-- attach -->` after the side chat reminder. Nothing new reaches the CLI; the model reads a comment and a
  blockquote. The quote is the selection's plain text (`QuoteText` drops the zero-width and thin spaces the
  reply's layout adds).
- **Reading** (`PromptQuotes`, ReadModel): a prompt that starts with markers and `>` lines shows the quotes
  apart from the message. `reply` quotes are drawn in the bubble (a thin bar, secondary text) above the
  message; an `attach` quote as an "Excerpt" card above the bubble. Anything that doesn't match exactly stays
  the prompt's text. Titles, prompt search and history use the message without its quotes; migration
  `v15-prompt-quotes` re-reads Sessions whose stored prompts start with a marker. Sessions quoted in the
  desktop app show the same way.

## Why

Quoting a line of a long reply is the most direct way to point Claude at it, and the desktop app already
writes a format both apps can read. Writing the same text keeps Sessions readable in either app. A context
menu instead of a popover: nothing appears when the user selects text only to copy it (principle 5, native and
calm), and it's a system component.

## Not chosen

- **The desktop app's popover with "Add to prompt" and "Send reply":** attention-seeking for every selection;
  Send reply alone saves a word of typing.
- **Quoting as Markdown (keeping bold, code):** the chip and the bubble show the quote as plain text, and the
  desktop app's quotes seen so far are plain.
- **Our own format:** the desktop app would show raw markers, and we'd still have to read its format.
