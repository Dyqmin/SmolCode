---
number: 0152
title: A reply's code card has Copy on hover, and Run for shell code, which runs it as a ! command
status: accepted
date: 2026-12-10
decided-by: Claude (requested by @Dyqmin)
affects: [docs/product/visual-design.md]
---
## Decision

Hovering a code card in a reply shows two borderless icon buttons at its top right, like the desktop app:
**Copy** (the block's code, without the language label) and, for a shell fence (`bash`, `sh`, `zsh`, `shell`,
`console`, `fish`), **Run**. Run starts the code as a `!` command in the Session's folder (`rerunShell(command:)`,
ADR 0068/0070): it shows as a shell card above the composer, goes along with the next message like any `!`
command, and commands that need a terminal are refused the same way.

The buttons are subviews of the reply's text view (`ReplyNSTextView`), placed from the layout manager's card
rects (`ReplyLayoutManager.codeCards`) on mouse moves; nothing is drawn or laid out until the pointer is over a
card.

## Why

Commands Claude hands over ("If you want the personal one back, run: …") had to be selected by hand and pasted
into a terminal. The desktop app offers both buttons on the card.

## Alternatives considered

- **Run in Terminal.app:** leaves the Session; a `!` command keeps the output where Claude can see it.
- **SwiftUI overlay per card:** the reply is one AppKit text view (ADR 0082); positioning SwiftUI over its card
  rects would need the rects pushed out on every layout.
