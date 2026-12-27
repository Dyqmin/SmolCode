---
number: 0170
title: Images go with a prompt as image blocks, pasted, dropped or picked, and show as thumbnails above it and in tool results
status: accepted
date: 2026-12-16
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/cli-facts.md, docs/architecture/read-model.md, docs/architecture/runners.md, docs/product/glossary.md, docs/product/visual-design.md]
---
## Decision

Images can go with a message, like in the desktop app and the TUI.

- **Attaching:** paste (⌘V, or ⌃V as in Claude Code's TUI; Paste is on when the clipboard holds only an image)
  an image or image files, drop them on the field, or pick them with **+** (images go
  as images, other files still as `@path` mentions). They wait above the field as 96 pt thumbnails with a ×,
  per Session, like Quotes and comments. A paste with text on the pasteboard stays text (rich text often
  carries a picture of itself); a paste or drop of files is taken as images only if every file is an image,
  otherwise their paths go in as before. Not in shell mode.
- **Sending:** the headless Runner writes the prompt with `content` as a block array, the `image` blocks
  (base64) first, then the text block, the desktop app's order; no text block when there's no text
  (cli-facts, "Images in prompts"). A Runner without the `imageInput` capability (the terminal) throws
  instead. Return or Send with only images attached sends them.
- **Limits:** PNG, JPEG, GIF and WebP within 3.75 MB and 8000 px a side are sent as they are. Anything else
  (TIFF from the pasteboard, HEIC, too big) is scaled to at most 2048 px and sent as PNG (with transparency,
  if it fits) or JPEG at 0.85.
- **Showing:** a prompt's images are thumbnails above its bubble, trailing, wrapping; a click opens the image in
  Quick Look (written to a temporary file, never under `~/.claude`). A prompt of images only is a prompt with no
  bubble. The TUI's `[Image #N]` placeholders stay in the text as written.
- **Tool results:** images Claude got back from a tool (a Read of an image file, a browser or computer-use
  screenshot: `image` blocks in `tool_result.content`) show in the step's result when it's opened, the same
  thumbnails, leading, above the result's text (no text box when the result is only images); "Show result"
  appears for a result of images only. The step knows only how many (`ToolResult.imageCount`); thumbnails are
  made off the main thread the first time the step is opened, reading the line once for all of its images, and
  kept in a cache of 300, not in the row.
- **Reading:** the outline counts a prompt's images from its block kinds (`EntryMetadata.imageCount`); the
  bytes are read again from the line only when its row is decoded (`PromptImages`), and the row keeps 256 px
  thumbnails, not the images. A prompt of images only has empty text: it's a real prompt, but gives the index no
  first prompt or history entry.
- **Edit, Rewind and Fork keep them** (2026-12-22, was ADR 0182; first only the text came back):
  - **Edit:** the prompt's images are sent again with the new text. They show above the editor, as before; the text may
    be empty when there are images. If one can't be read, the edit stops before anything is rewound and says so.
  - **Rewind and Fork from a prompt:** its images go back to the composer with its text, where each can be removed. An
    image already waiting there isn't added twice (a rewind undone and made again).
  - The full images are read again from the prompt's line in the transcript, once per line, off the main thread
    (`ShownImage.originals`); rows still keep thumbnails only.

## Why

Screenshots are a large part of how people show Claude a problem, and both official apps take them. Sending
blocks in the desktop app's order keeps our transcripts the same as its. Lines with images run to megabytes, so
the read model keeps only the count and a thumbnail is all a row holds.

Images dropped from an edited prompt without a word had Claude answer about a screenshot it no longer saw.

## Replaces / alternatives considered

- **Saving the image to a file and sending `@path`:** Claude reads it with the Read tool, a tool call per image
  and a file the user didn't ask for; the desktop app sends blocks.
- **Keeping the decoded images in the row:** 200 cached rows could hold hundreds of megabytes.
- **Leaving scaling to the CLI:** unverified for stream-json input; an oversize image would fail the turn.
- **Thumbnails for tool results made when the row is decoded**, like prompts': a group can hold dozens of
  screenshots, decoded whenever the row scrolls into view, for results that are usually never opened.
- **A × on each image when a prompt is edited:** more to build; Rewind already puts the message in the composer, where images
  can be removed and added.
