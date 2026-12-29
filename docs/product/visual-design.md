# Visual design

How the app looks. [Principles](principles.md) say what the UI must do (Attention states, one spring, no
modals); this page says how it's drawn. Decided in [ADR 0033](../decisions/0033-visual-design-language.md).
Tokens live in `Theme` (module Layouts), so mods and Layouts reuse them.

The reference is Droppy's style: native, calm, one continuous surface that changes shape. What carries
over to a window: continuous corners everywhere, no card around content that doesn't need one, one flat
button family, a 4 pt grid, and containers that make room before their content arrives.

## Surface style

The look is data: a **theme preset** (Settings › Theme) is a JSON file of the `Theme` tokens it changes, bundled
(JetBrains Islands, the default since [ADR 0186](../decisions/0186-jetbrains-islands-is-the-default-theme.md); Stone, Amber, Monochrome, Geist replies, Classic, macOS) or the user's own in Application
Support › SmolCode › Themes ([ADR 0089](../decisions/0089-design-system-presets-monochrome-geist.md)). The preset's
`Theme.surface` picks how the window and glass are drawn; Settings › Appearance picks the tone for every preset:
**Dark** (default), **Light** or **Match system** ([ADR 0124](../decisions/0124-appearance-is-a-tone-macos-is-a-theme.md)).
Settings › Code theme picks a preset for the code views only, the Files panel (code view, path bar, tree) and Find in
Files: **Inherit** (default) uses the app's theme; another preset brings its colors, text levels, accent and code
colors there ([ADR 0125](../decisions/0125-code-theme.md)). Settings › Code appearance does the same for the tone:
**Inherit** (default), Dark, Light or Match system ([ADR 0125](../decisions/0125-code-theme.md)). The colors are in `Theme.palette`:

- **Ink** (every preset but macOS): warm stone shades instead of borders (ADR 0098), dark unless the Appearance is
  light (ADR 0102, 0124: `Theme.inkTone`; the shades come from the preset's `lightPalette`, see below). JetBrains Islands
  is cool instead: window and sidebar `#26282C`, content panel `#191A1C`, tiles `#313337`, raised panels `#26282B`; its
  light has window `#E9EAEE` and a white content panel. The other values here are Stone's, the base every preset
  builds on (`Theme.base`): window `#1C1A17` (opaque)
  with the sidebar on it, the content panel `#252320`, tiles `#33302C`, raised panels `#2B2926`. The Amber
  preset has ADR 0097's cooler shades and amber accent; Monochrome the neutral near-black ones.
  The composer's glass is tinted with the window's shade at 80% (ADR 0098) and gets a 1 pt edge, white 18% at the top to 8% at the bottom
  (ADR 0063).
- **Ink light** (ADR 0102): the same surfaces from `Palette.light`: window and sidebar `#EFEBE4`, content panel
  `#FAF8F4`, tiles `#E9E4DC`, raised panels and fields white. Edges and shadows that were white or deep turn
  dark and faint (raised edge black 8%, shadow 14%; glass edge black 6% → 12%). Amber and Monochrome have their own.
- **System** (the macOS preset, ADR 0124): system backgrounds, clear glass, no stroke, in the Appearance's tone.

The rules below hold for both, except where they say "system".

## Surfaces

Five kinds, and nothing else:

| Surface | Used for | Look |
|---|---|---|
| **Window** | sidebar, transcript, terminal | system: system backgrounds; ink: `palette.window`, the sidebar `palette.sidebar`. Content runs under the composer |
| **Glass** | floating chrome: composer | Liquid Glass (`glassEffect`), regular variant |
| **Panel** | the content panel (`panel` Layout node, ADR 0090) and tiles inside popovers | ink: `palette.content` for the content panel, `palette.panel` for tiles; system: the text background with a hairline |
| **Raised** | chrome over the transcript that must read at a glance: alerts, the command Picker, prompt history, the undo pill (ADR 0063) | ink: opaque `palette.raised`, 1 pt edge white 10%, soft shadow; system: glass |
| **Wash** | things inside content: your prompts, code, tool results, approval cards, buttons | flat fill, `primary` at 6–10% opacity, no stroke |

- Glass is only for things that float above content. Content never gets glass, and glass never gets a
  shadow of its own (nor a stroke, in system; ink adds only the edge). Code: `floatingGlass(theme)`.
- Raised panels (`raisedPanel(theme)`) are the exception that has a shadow, in ink only. Their × is a
  `DismissButton` (22 pt circle with a faint fill).
- A wash surface gets a tint only when it carries an Attention state: approval cards use the "needs you"
  color at 8% with a 1 pt stroke at 35%; errors use red the same way.
- Every corner is continuous (`.continuous`). Radii (`Radius`): **3.5** (inline code chips), **6** `small` (tool
  rows, small buttons), **8** `control` (tabs, icon buttons' hover wash, comment cards), **10** `medium` (code
  blocks, wash cards), **14** `bubble` (prompt bubbles, message fields, sidebar and popover rows), **22** `large`
  (popovers, raised panels, Picker), **28** `panel` (the composer; ADR 0089).
  Nested shapes are concentric: inner radius = outer radius − padding.

## Layout

- The window opens at 1180 × 760 (minimum 720 × 440). The system title bar is hidden. The sidebar and the panels
  (Session, side pane, Debug) are **square and flat** and fill the window: no gap, corner or shadow, only a 1 pt
  hairline below the bars at the side panels' edges, grabbed over `spacing.panelGrab` (8 pt). The sidebar and
  the Session meet with no line, and the top leading corner of what's beside the sidebar, under its bar, is rounded
  (radius `medium`, ink only), whichever panel is there: the Session's, or the maximized side pane. Color does the
  rest: the sidebar on its own shade, the panels on `palette.content` under their bars (ADR 0190). Small things stay round: the
  composer, bubbles, cards, buttons, selected rows. The terminal sits inset in the Session's panel on the window's
  shade with a hairline edge.
- **One bar per panel** (`PanelBar`, ADR 0190), all `TitleBar.height` (32 pt) with no lines in or under them,
  all on the sidebar's shade (ink: `palette.sidebar`; system: the sidebar material), so they read as one strip across
  the window. Empty space in any of them moves the window.
- **Scroll bars** are the system's thin ones, also with a mouse connected: they show while scrolling and for a moment
  when the pointer enters a panel (`PanelScrollView`). "Always" in System Settings still wins (ADR 0190).
- The transcript fills the detail column edge to edge and scrolls **under** the composer
  (scroll edge effect from the system). The floating parts come from the Layout's `overlay` node
  ([layouts](../architecture/layouts.md)).
- Transcript content sits in a **readable column**: at most 728 pt wide (ADR 0087; was 680), centered, 24 pt side margins (ADR 0040).
- Everything steps on a **4 pt grid** (`Spacing`: `xxs` 2 for the tightest gaps, `xs` 4, `s` 8, `m` 12, `ml` 16,
  `l` 20, `xl` 24, `xxl` 32; ADR 0075). Transcript rows are 8 pt apart on each side; a new prompt starts 28 pt
  (`l + s`) below the previous turn (ADR 0040).
- **No raw numbers in AppUI** (ADR 0075): padding, stack spacing, radii, font sizes and small control sizes
  come from `Theme`; a tuned value is a sum of tokens. `DesignTokenTests` checks it; a line that really needs a
  raw value says why after `// raw:`. Small controls: `controls.icon` 22 pt, `controls.send` 26 pt.

## Typography

Fonts are tokens (`Theme.fonts`, ADR 0089): chrome is **Geist** and **JetBrains Mono** (bundled; ADR 0120:
paths, key caps, diffs, the Files panel's code, Find in Files), replies and
prompts keep the **system font** (SF Pro, SF Mono). Views use `Font.ui`/`uiMono` for chrome and
`Font.reply`/`replyMono` for transcript text, never `.system(…)`, so a preset can swap either. The transcript
reads at the sizes of the `Typography` theme token (ADR 0040), tuned against the desktop app. Chrome uses the system text styles, or `type.ui` (13), `type.uiSmall` (12),
`type.uiCaption` (11), `type.glyph` (9, chevrons) and `type.title` (17) where a fixed size is needed (ADR 0075).

| Role | Style |
|---|---|
| Agent prose, prompts, lists | `type.prose` (15 pt), line spacing `type.proseLineSpacing` (+6); blocks `type.blockSpacing` (14) apart |
| Lists in replies | indented a gutter (2 × `spacing.ml`) per level, markers drawn in the gutter, numbers right-aligned (ADR 0085); items `spacing.xs` apart, a `spacing.s` more after the list; bullets are text-colored dots, a ring when nested (ADR 0085) |
| Headings in replies | semibold, h1 prose + 5 pt, h2 + 3, h3+ + 1; ink: `palette.heading`, brighter than body |
| Step group lines, steps, thinking | `type.secondary` (14 pt), `secondary` |
| Code blocks | `type.code` (13 pt) monospaced; commands and tool results 12 pt; inline code monospaced at 0.9 of the surrounding size in replies (ADR 0084) |
| Sidebar Session title | `.body` |
| Captions, times | `.caption`, `secondary` |
| Ticking values (times, counts, tokens) | `.monospacedDigit()` |

## Color

Color is used where it carries information (ADR 0065). Light and dark come from the system (system style;
ink is dark or light by its tone, ADR 0102). Values below are Stone's dark ones unless they name a preset; light ink's are in `Palette.light`.

- **One accent:** the preset's (`palette.accent`): `#3574F0` blue in JetBrains Islands, the default; warm near-white
  in Stone (`#F3EFE8`, `#1C1A17` in light appearance; ADR 0098), amber in Amber. Never the system accent. It's the window's tint: Send and the one primary action, focus, a
  chrome button's "on" fill. Text on it uses `palette.onAccent`. The selected Session row uses
  `palette.selection` with `onSelection` text (the accent, filled). Code uses `.tint`,
  not `Color.accentColor`.
- **Links** in replies are a calm blue, underlined, not the accent (`palette.link`; ADR 0066).
- **Attention dots:** all filled. Amber `#FBBF24`, pulsing fast (needs you); gray, pulsing slowly (working); green,
  still (done, not reviewed); no dot (idle) (ADR 0067). The Cache ring is 16 pt around an 8 pt dot,
  even sizes so the dot stays centered on 1x displays.
- **Usage bars:** neutral below 60%, amber from 60%, red from 85% (`UsageLevel`); the value takes the
  same color.
- **Inline code:** a neutral chip between text and background (`primary` 10%), 3.5 pt corners, no color of
  its own (`InlineText`, and `ReplyLayoutManager` in replies; ADR 0066). A span that wraps gets a chip per
  line, around its glyphs only (ADR 0084).
- **Text levels (ink, ADR 0099):** chrome text `palette.text` `#F3EFE8`, then `textSecondary` `#A39C92`,
  `textTertiary` `#9D978D`, `textQuaternary` `#7D7973`; every bundled palette meets WCAG AA on each surface (4.5:1 for
  text, 3:1 for quaternary; ADR 0168, `PaletteContrastTests`). In SwiftUI use
  `.foregroundStyle(.textSecondary)` / `.textTertiary` / `.textQuaternary`, never `.secondary`: on a `Text` that one
  fades the first level instead (ADR 0184, `DesignTokenTests`). The sidebar uses fixed `theme.textColor(_:)`, AppKit
  text `ThemeText.color(_:)`.
  Popovers and sheets are opaque `palette.raised` (`themedPresentation`).
- **Text hierarchy (ink):** reply body `#DCD6CC`, headings `#F8F5EF` and larger, `secondary` for metadata, `tertiary` for hints. Labels on Session cards use
  `Color.cardLabel` (primary at 75%). Prose is never dimmed to look calm; metadata is.

## Components

### Shared components

A control used in more than one place lives in `Components.swift` (surfaces and button styles in
`DesignSystem.swift`) and is reused, never rebuilt (ADR 0075):

| Component | Use it for |
|---|---|
| `MessageField` | Writing to Claude outside the composer: side chats, plan comments, Revise. Return sends, Shift-Return adds a line, Escape cancels, stop while busy. `messageFieldSurface(theme)` when it stands alone |
| `IconButton` | An icon-only action: the reply and prompt action bars, panel headers (+, ×) |
| `RemoveButton` | The small × in a chip or comment card |
| `Hairline` | A quiet 1 pt separator (`primary` at 7%) between panes inside a surface (Session search, Find in Files, the Files panel's header and tree); the system `Divider` is too bright on ink, so it's only used in menus and system Pickers |
| `UsageBar` | Every usage bar (context under the field, the context meter, plan usage): one height (5 pt), a faint track, the fill colored by `UsageLevel`, optional marks (compactions, pace) |
| `DismissButton` | The × of a raised panel or card (22 pt circle) |
| `.wash` / `.washProminent` / `.washCircle` / `.washCircleProminent` | Every button with a label or a symbol (`WashButtonStyle`) |
| `.wash(radius:)`, `floatingGlass`, `raisedPanel` | The surfaces (see "Surfaces") |

### Screens

- **Bars** (ADRs 0103, 0190): 32 pt tall, so their controls share the traffic lights' center line. The **sidebar's**:
  the traffic lights, Show/Hide Sidebar, New Session and Find Session, side by side (one set for the window, drawn above
  the bars, so quick clicks on the toggle all count). The **Session's**:
  "folder / title" (13 pt; the folder medium `secondary`, a `quaternary` slash, the title semibold) and the **prompt
  cache timer** (no status pill: the sidebar's dot says it) (a 13 pt ring with a pie that empties, "4m" monospaced;
  amber with an amber wash under a minute; "–" when cold), which opens **Usage** (context ring and tokens, cache pie
  and time left, Remote Control); trailing, Terminal. While the sidebar is hidden, the sidebar's controls sit
  before the title. The **side pane's** (ADR 0194): its tabs (symbol and name, a side chat's being its question, up to 160 pt; 26 pt tall, the chosen one washed, × on hover),
  and **+** (a popover: Files, Changes, New terminal, New side chat, then the side chats without a tab). **Maximize** (⇧⌘M, arrows pointing out; pointing in to go
  back) sits before the toggle, with a Needs you pill before it when the covered chat waits for an answer (ADR 0195). The pane's **toggle** has a fixed place at the window's top
  trailing corner, over whichever bar ends there. Its icon and the sidebar toggle's are a pair (`PaneIcon`): a window with the panel
  marked off at its edge, filled while the panel is open. Files has a
  second row of the same height: the open files' tabs, Find in Files, the tree's toggle (a list
  symbol); Changes has the open diffs' tabs and its list's toggle (ADR 0196). A side chat has none; a new one says what it asks about. Buttons are `ChromeButtonStyle`,
  which the bar makes true icon-only circles of `controls.icon + xxs` (24 pt, clear of the window's edge) through
  `chromeCircle`: a faint wash or none, the accent fill while their surface shows. The window title is still set for
  the Window menu.
- **Floating composer** (ADR 0200): over a maximized Files or Changes tab, `spacing.l` from the bottom, centered, on the field
  surface with a soft shadow. The bar: 340 pt wide, `composerSend + s` tall, the text on one line (`secondary` while it's a
  status), a `text.bubble` "2 comments" and a paperclip count in accent on a 15% accent capsule, the mic. Clicked, the surface
  grows on the spring to the readable width while the contents fade; the field has no surface of its own inside it.
- **Harness icon** (ADR 0213): the Claude or Codex logo in its own colors, as tall as the text, in front of a Session's name in the sidebar
  and Session search, in the model button under the field, and on the model menu's rail.
- **Environment card** (ADRs 0103, 0199): off by default, shown by its button in the Session's bar, left of Terminal (accent
  while on). 280 pt at the panel's top-trailing corner, on the field surface (radius
  `l`): this Mac's name with a "Local" pill, a hairline, the branch in monospace (a "worktree" pill when it is
  one), a Changes row with `+N −M` in the diff colors that opens the Changes tab's Session list (ADR 0196), and a Connectors chip ("6
  connectors ⌄", like the folder and branch chips) whose popover holds the folder's switches, Refresh and Manage…;
  the only place they're switched. Every row's icon sits in one fixed-width column at the same inset
  (`CardIcon`, `CardRowButtonStyle`, ADR 0135). A new Session
  shows it whatever the button says, in the center under "What are we working on?", 388 pt wide, with a folder row, a branch row (a long name wraps) and a
  Worktree switch, a caption under it while on. The folder and branch rows open **attached menus** (`DraftMenus`): a raised panel as wide as the card, `spacing.xs` below the
  row, which stays washed; at most 372 pt tall; a 48 pt search line whose icon and text sit in the card's columns, a hairline, 36 pt rows with
  no icons, like the model menu's (radius `bubble`; `Wash.on` highlighted, `Wash.hover` under the pointer), section headings in `uiSmall`, details trailing, the check mark last. A menu opens out of its row on the spring (from 90% scale, fading in) and goes back the same way; its height
  follows its rows on the spring. The card moves on the spring too when the Worktree switch or a wrapped name changes its height. Another folder changes the card at once. The transcript and composer column stays centered in the panel
  and moves left only as far as it must to clear the card, while the transcript's scroll view keeps the
  panel's full width, its scroller at the panel's edge and its full height. The card sits `spacing.m` from the panel's top and trailing
  edges, and further in by the scroller's width only when scroll bars always show; narrow windows hide the card.
- **Under the field** (ADR 0103): quiet pills (12.5 pt, 26 pt tall, a wash on hover or while open):
  the permission mode (Plan in the link blue, Accept edits in the added green, Bypass in the removed red, each
  with a 13% wash of its color), then the agent's logo (when Codex is set up too), the model, and the effort as small
  accent bars with its name. The model always shows with its version ("Opus 5.5", never "Default"; ADR 0175).
  The model menu (ADR 0214): before the first prompt a rail of agent logos at the left; the agent's name, three models by name only, and "More
  models", which opens beside it; then "Effort" with the level's name and a 20 pt track with a dot per level: the chosen
  one filled with the accent, the ones below it on a 35% accent wash. Pointing at a dot names its level. On the right, "Context",
  a 72 pt `UsageBar` and "31% (1M)". The controls sit `spacing.xs` above the panel's bottom edge.
- **Composer field** (ADRs 0092, 0100, 0103): + (attach), the text, mic and Send as 36 pt circles, 7 pt inset.
  Long or multi-line text takes the whole width and the buttons drop to a row under it (radius `panel − xs`).
  Behind the composer the transcript fades out: the panel's color, clear to solid over `spacing.xl` above the
  field, then solid down to the panel's edge, across the column and its margins (counted in the composer's
  height, so a transcript at its end stops above it).
- **Sidebar** (ADR 0090): the **Workspace card**, one 32 pt line (ADR 0208): a 20 pt tile with the initial, in line with the
  names and titles below, the name (13 pt semibold), the Account in tertiary unless it's the default, a chevron like a
  Section's, and at the end a dot when a Session elsewhere needs you; no fill, a wash (radius `bubble`) on hover and while open.
  It opens the Workspace menu (360 pt; per Workspace the tile, name, "N folders · M Sessions" in tertiary, and a check mark or
  the dot; New Workspace, Manage Workspaces); then the Sections as quiet captions (name and a chevron; ADR 0108): the whole 32 pt row (an ordinary List row, 4 pt under a collapsed Section's, 15 pt under the rows of an open one) collapses the Section, and on hover gets the rows' wash, primary ink and a +. Dragged (ADR 0209), it's the `raised` fill under a wash, with a hairline edge and a soft shadow, over folded
  Sections that slide aside with the shared spring; and
  two lines per Session (ADR 0180): the title, with the forks chevron at the row's end; under it how long ago it was last active
  ("5m ago", caption size, secondary ink, monospaced digits) and, at the end, its pull requests and the cache ring
  (Attention dot), centered under the chevron (ADR 0190). A row is as tall with the dot as without. A title too long fades out at its end (`FadingTitle`). Forks sit indented under their original, no branch
  symbol. The selected row is filled with `palette.selection` (radius 14, 2 pt between neighbouring rows; ADR 0097), and its dot, cache ring and
  PR mark take shades that show on that fill (3:1, `Theme.colorOnSelection`, ADR 0184); hover is a faint wash, and
  lifts the selected fill a little (ADR 0108). The repo isn't repeated: the Section
  says it. At the bottom the **Plan usage** card (ADR 0103): radius `large` on the content shade, no title, one
  12 pt line per limit (ADR 0207): "5h" / "Week" in secondary, a `UsageBar` with a pace mark for the share of the window that has
  passed, the share used (its `UsageLevel` color from 60%; `tertiary` while the reading is stale), and "4h 23m" to the
  reset in `tertiary`. Hover opens a hover card (ADR 0177; 352 pt wide, 16 pt padding, bottom edges level): "Plan usage", with the
  harness once there are two and the Account if it isn't the default, and
  "Updated 3m ago", then per limit its full name and "1% used", the bar, and "Resets 21:40 · 4h 23m left" with "12% of time
  passed". A refresh `IconButton` in its header shows only while the reading is stale (none yet, older than 15 minutes, or
  a window has reset).
- **Your prompt:** a wash bubble (radius `bubble + xs`, the bottom-trailing corner `small`; ADR 0092) on the trailing side, at most 85% of the column. No "You"
  label (VoiceOver still says it). Quotes in front of it (ADR 0110) sit in the bubble above the message: a
  2 pt bar and the quote in secondary text. A side chat's quote is an "Excerpt" card (hairline border, radius
  `bubble`) above the bubble. Waiting quotes show as `QuoteChip`s (reply arrow, one line, ×) above the field.
- **Agent prose:** no container. Full weight, full column width. A whole reply (prose, lists, code, tables) is
  one selectable text, so a selection runs across its blocks ([ADR 0082](../decisions/0082-reply-text-in-appkit.md));
  cards, chips, bars, list markers and the code label are drawn behind it by `ReplyLayoutManager`, not
  selectable. The selection is drawn around the text only, line by line, and Copy writes HTML and Markdown
  that keep lists, bold, code and tables ([ADR 0083](../decisions/0083-reply-selection-and-copy.md)).
- **Tool runs and Thinking:** plain text, like the desktop app (ADR 0155): the summary in secondary ink
  (primary on hover) and a chevron, no capsule or symbol; a failed group keeps a red symbol before its red title. Expanded steps sit in a wash card. Errors use the red wash and are always open.
- **Pull request links** (ADR 0153): `arrow.triangle.pull` in system purple at 85% of the text size before the
  link, a thin space, then the link in the link color; a bare URL reads "repo#N", then " · title" once GitHub
  answered (ADR 0177).
- **Sidebar pull requests** (ADR 0177): at the end of the row's second line, before the Attention dot (ADRs 0180, 0190), the PR glyph (`arrow.triangle.merge`
  when merged, else `arrow.triangle.pull`) at caption size, semibold, then the count when more than one, in the
  state's colour: open `added` green, draft secondary ink, merged `merged` soft purple (system purple in the macOS theme), closed `removed`
  red, tertiary until GitHub answers. Hover (350 ms) opens a hover card just right of the sidebar, its first row
  level with the Session (ADR 0177): no arrow, the raised panel (radius 22, the window's shadow), 352 pt wide,
  8 pt padding; per PR a row (radius 14, a wash on hover) with the title (13 pt, regular, one line), then the
  state's glyph and name in its colour · `repo #N` in secondary · `+N −M` in the diff colours (12 pt, monospaced
  digits, numbers verbatim).
- **Step group titles** (ADR 0151): after the title, a failure badge in red ("Failed", "2 failed") or a refusal
  badge in tertiary ("Blocked"), then the edits' `+N −M` in the diff colors (a zero side left out). An auto mode
  refusal inside the group is labeled "Blocked" with `shield`, like "Stopped" and "Declined".
- **Files changed** (ADR 0150): at the end of a reply, above its action bar, a card with the Next step's hairline
  outline (radius `bubble`, no fill), one line per file changed in the turn: `chevron.left.forwardslash.chevron.right`
  in secondary, the file name, and the lines added and removed in the diff colors (a zero side left out), secondary
  reply text, padding `ml` × `m`; hover adds the hover wash, a pointing hand, the full path as help. A click opens the
  file's changes in the Changes tab.
- **Nested Sessions** (ADR 0205): the offer and Suggested task cards have the Next step's hairline card: a caption, the
  title, for a suggestion two lines of its brief, where it will work ("In this folder" / "New worktree"), then Options at the
  start and the two buttons at the end, the one that starts it `.washProminent`. The offer has a "Don't ask again" menu beside
  Options (ADR 0205). A started one is a filled row (4% wash,
  `radius.bubble`): title over what it does now, one line each, then model, Attention dot, chevron; "Needs input" in the
  needs-you color. A card that's over is one dim line. A child's first row is a caption with its parent's link over a
  hairline card: Task, and Context folded; in a nested fork it's below the copied conversation, "Forked by Claude from", with no
  Context (ADR 0211). A message from the parent looks the same: a caption over a hairline card.
  A child's request above the parent's composer is the ordinary approval card with a caption on top, "Request from" and the
  child's title as a link (ADR 0206).
- **Next step** (ADR 0143): the transcript's last row when the last turn left a question: no fill, a 1 pt
  hairline outline (`primary` at 10%, radius `bubble`), padding `ml` × `m` with `xxl` on the trailing side for a
  `.washCircle` close button (`xmark`) in the top corner. No caption, except "Waiting for your answer" (with
  `arrow.turn.down.right`) when the turn is blocked. The recap is in secondary reply text and the question in
  regular reply text. The answers are one `.washProminent` button (the agent's pick, with `⌘` and `↩` KeyCaps drawn in the label's color, `onFill`, so they read on any accent) and
  `.wash` buttons. No motion. An earlier turn's next step is a quiet disclosure row (ADR 0143): the question with
  `arrow.turn.down.right`, opening to the recap in secondary reply text and the answers as a plain list.
- **Code blocks:** wash (radius 10), 12 pt monospaced, padding 12. In a reply, hovering a card shows borderless
  icon buttons at its top right (ADR 0152): `doc.on.doc` Copy, and `play` Run for a shell fence (`bash`, `sh`,
  `zsh`, `shell`, `console`, `fish`), in secondary label color.
  Fenced code in a prompt (`PromptFences`) is the same card inside the bubble (wash 6%); the rest of a prompt
  stays plain text, no other Markdown.
- **Tables** ([ADR 0087](../decisions/0087-reply-tables-and-wider-column.md)): no card; prose-size text, semibold
  header, a hairline under every row but the last, rows padded `spacing.s` above and below, columns `2 × spacing.m`
  apart, the outer columns flush with the text around them. Inline code wraps before a `.` and after a `/`.
  Columns are sized by content like a browser's auto table: each gets its longest word and its header, and the
  rest goes to the columns with the most text. Every line in a cell is as tall as a line of text
  ([ADR 0087](../decisions/0087-reply-tables-and-wider-column.md)).
- **Highlighting:** code and diffs are colored with giallo and TextMate grammars
  ([ADR 0111](../decisions/0111-giallo-textmate-highlighting.md)), by role: in ink, the theme's `palette.syntax` colors (ADR 0123; a role it lacks takes its parent's, then the
  system color; the Files panel and Find in Files take the code theme's); otherwise system colors: keywords pink, strings red, numbers and constants orange, types teal,
  functions blue, properties purple, comments secondary. The JetBrains Islands preset sets them.
- **Terminal tab (ADR 0197):** a shell on the panel's own surface, no card around it: `chromeMono` at `type.ui`, the theme's text color for text
  and caret, the 16 ANSI colors from the theme's own hues (`Palette.ansi`: red `removed`, green `added`, yellow `needsYou`, blue `link`,
  magenta `merged`, a fixed cyan), each fitted to 4.5:1 on the panel, `spacing.m` before it and `spacing.s` above and below. Without a shell: a short line and New Terminal.
- **Files panel (ADR 0112, 0113, 0194):** the side pane's Files tab. Its first row holds 26 pt tabs
  (the file-type icon, then the name in the UI font at `type.ui`, the tree's size; the chosen one washed; on hover × over the name's end, the name fading under it, × gets a
  circle when hovered), Find in Files and the tree's toggle as ghost chrome. Then a hairline and the viewer leading, under the file's path as monospaced segments (a
  wash on hover; each opens a small tree of its folder) with a ⋯ menu trailing, the tree trailing (it can hide). Code 12 pt monospaced with tertiary line numbers. The list: 24 pt rows (a JetBrains New UI tree row, not the system's sidebar size), names at `type.ui` (a long one cut in the middle, the whole name as tooltip) on the panel's surface selected and hovered like Session rows, full-colour JetBrains file-type icons (ADR 0139), a
  6 pt dot for git changes (orange modified, green new) on files and the folders holding them; what git ignores has its name in tertiary and its icon at 50% (ADR 0203). **Changes** (ADR 0196, `plusminus`)
  is laid out the same, with a segmented control (Session · Git) over its list. Its
  lists (ADR 0145): rows of icon and name, its folder under the name in tertiary a step smaller (the row as tall as its two lines; the path as tooltip), with `+X −Y` trailing in the theme's
  `added` / `removed` colors, a step smaller and monospaced; a deleted name struck through in secondary; untracked
  files under an "Unversioned Files" row with a folder icon and their count. A diff in the code view: added lines
  and their gutter washed in `added` at 14%, removed lines between the lines on `removed` at 14%, syntax-colored;
  the path's row, its path plain text, adds `+N −M` and chevron ghost buttons for the previous and next change, then Show Whole
  File / Fold Unchanged Lines (arrows out of / into a line) and Open File (`doc.text`); where
  they don't fit they're in the ⋯ menu. A diff tab looks like a file's; a file open from both lists has Session or Git after
  its name in tertiary, a step smaller. Folded unchanged lines: a bar a line and `spacing.s` high, the code's
  text color at 5% (10% hovered, pointing hand), "N unchanged lines" in secondary at `type.uiCaption`; in the gutter
  a semibold 10 pt `arrow.up.and.down`, or `arrow.down` / `arrow.up`, secondary (primary hovered). Code comments
  (ADR 0114): + in an accent circle before the hovered line's number; cards under the line with a radius-10
  hairline and a faint wash ("Line N" caption, the field or the note; pencil and trash as ghost icons on hover);
  waiting comments as chips above the composer like Quotes (`text.bubble`, file:line in monospace, ×). Sent,
  each is a card in the prompt bubble under any quotes (ADR 0114): file:line and the code in secondary monospace,
  the note in prose, a radius-8 wash that deepens on hover; a click opens the line. Code attached as context
  (ADR 0117): a Quote chip with `text.quote` and file:line in monospace; sent, the Excerpt card adds file:line
  after "Excerpt" and opens the line on click. A file attached from the tree (ADR 0141) is a token in the
  composer's text: the 16 pt file-type icon and the file name in the accent color on a 15% accent capsule, the
  path as its tooltip; a click opens the file. Images (ADR 0170): `controls.imageThumbnail` (96 pt) squares,
  radius `medium`, a 12% hairline, wrapping with `spacing.s` gaps; waiting above the field (leading) with a ×
  on a material circle at the corner, sent above the bubble (trailing), in an opened step's result above its
  text (leading); a click opens Quick Look. Narrower than 280 pt it says "Not enough
  room" instead of squeezing.
- **Plan (ADR 0072):** the approval card for a plan is short (title, "Open plan" link, the decision row:
  Reject and Revise… as wash buttons on the leading side, Accept as a wash button and "Accept and use auto
  mode" as the one prominent button on the trailing side; Accept is the prominent one when the Session goes back to Auto or a looser mode). The Plan view is AppKit text in the transcript's
  type sizes; commented text gets a 22% accent mark, and "Add a comment" is a native popover under the
  selection. While it's open the card is away, as it has the same buttons. Any answer, Revise too, goes back to the transcript, and so does
  a plan that's gone; the next plan comes with its card. Plan mode shows as an accent-tinted `Plan mode` capsule above the text bar.
- **Popovers** (ADR 0093): the command Picker, prompt history and MCP servers. Rows at least 40 pt, a neutral
  highlight (radius 14); commands are `/name  summary` in one line with the source as a pill; history has its
  scope as a chrome button with ⇥ beside the search field; MCP has a switch per server.
- **Session search** (ADR 0094): a sheet of results and a preview. The field (13 pt) sits in the search
  dialogs' 44 pt bar (`SearchDialogBar`, ADR 0118). The scope is a chrome button with ⇥ beside the
  field; rows have the Attention dot and the matched prompt with marked words; the preview has the status pill,
  a monospaced location line, Open ↵ and a footer of keys.
- **Find in Files** (ADR 0118): a 980 × 680 sheet, top to bottom: the 44 pt bar with the 13 pt monospaced field,
  the count and the Aa, W and .* toggles (chrome buttons, tinted while on); 250 pt of rows (the line in 12 pt
  monospace from its first non-blank character, syntax-coloured (a Markdown line inside a fenced block in the
  block's language), matches in the find highlight colour at 45% in
  the text colour, "first/…/file.ts 113" secondary on the
  trailing side, the highlighted row washed); the file's name and folder with Open ↵; the code view with matches
  washed (find highlight at 25%, the current one at 55%, in the text colour); a footer with the folder and the keys.
- **Composer:** an opaque field (ink: `palette.field` with a 1 pt `fieldEdge`; system: glass; ADR 0100), radius
  28 (`panel`), 14 pt chrome text, floats at the bottom with 12 pt around it. Send is a filled accent
  circle of `controls.composerSend` (the one primary action); Stop is a wash circle. The command Picker and
  prompt history open as wide as the composer (ADR 0092). The Picker is glass in the same container and
  grows out of the composer (`glassEffectID`).
- **Shell mode (ADR 0068):** `!` shows a neutral `!` chip in the composer. Shell cards are wash cards
  (radius 10): `$ command` in 13 pt monospaced, output 12 pt `secondary`, red tint and "exit N" when it
  failed. Attached commands are pills above the text bar. Cards show elapsed time (`.caption`, `tertiary`,
  monospaced digits) and a ↻ re-run; a failed pending card has one wash button, "Ask Claude why it failed".
  The text bar types in monospace while in shell mode (ADR 0068).
- **Approval cards:** wash cards with the "needs you" tint, above the composer on an opaque content-colored
  surface (ADR 0092). Buttons from the wash family; the
  default action (Allow Once, Answer, Approve Plan) is the one filled accent button. What will run is never cut
  silently: past 12 lines or 800 characters a "Show all 40 lines" button opens the rest in a scrolling box.
- **Buttons:** one flat family. A symbol is a circle, a label is a pill, neutral wash by default, accent
  fill for the single primary action. No bordered buttons inside content, and wash and glass never mix
  on one button.

## App icon

A white mouse steering a boxy terracotta head by two cables, on solid `#1E1F22`
([ADR 0198](../decisions/0198-app-icon-mouse-at-the-controls.md)). It's an Icon Composer package,
`SmolCode/AppIcon.icon`, with a glass group each for the mouse, the cables and the head; Xcode builds the glass icon
and the `.icns` from it.

## Motion

- The one spring overshoots slightly, like Droppy's (ζ = 0.8, ADR 0044); it never bounces back and forth.
- **Room first, then content:** a container (expanding step, Picker) changes size on the
  spring; its content fades in on the same spring from 98% scale, never cross-fading two boxes.
- **Panels beside the Session** (sidebar, side pane, Debug) slide in from their edge of the window at their full width and out again on
  the spring, without its overshoot; the Session's text wraps once, as the slide starts, and glides to its new place (ADR 0202).
- Hover and press: a pressed button scales to 97% on the spring and comes back. Something with no fill of its own gets a
  `primary` wash: `Wash.hover` 7%, `Wash.on` 10% (selected, or its popover open), `Wash.pressed` 14%; what has a resting
  fill deepens it (ADR 0188).
- **The current choice** in a menu or Picker has a checkmark at the row's end (`ChosenMark`); the row keeps its icon (ADR 0188).
- **Button order:** refusing or going back leads, the primary button ends the row, in cards as in sheets (ADR 0188).
- **Running shine** (ADR 0155): a running step's title has a soft band of primary ink sweep across it left to
  right in 1.6 s, then rest, every 2.8 s (Core Animation, ADR 0146), with the step's elapsed time after it. The transcript's last step group shines too, without a time, while the
  turn runs and nothing streams after it.
- **Streaming text** (ADR 0138): shown at the pace it arrives, smoothed; each new character goes from clear to
  full ink along the spring's step response up to its first crossing (~0.23 s with the default spring), so the
  reply's end is a soft edge while it streams. Cards, chips and list markers fade in with their text.
- Reduce Motion: no animation at all, same as today (no running shine; streaming text shows as it
  arrives).
