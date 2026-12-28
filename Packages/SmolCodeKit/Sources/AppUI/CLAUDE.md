# AppUI

App shell, components, view models, Picker, Chip. Read [overview](../../../../docs/architecture/overview.md),
[layouts](../../../../docs/architecture/layouts.md), [commands](../../../../docs/architecture/commands.md) and
[principles](../../../../docs/product/principles.md) first. UI is built from the Layout file via the Component registry, not a
hard-coded hierarchy. Adapt to `StrategyCapabilities`, never to concrete Runner types.

Where code goes (ADR 0232): state in its feature's store (`Usage/UsageStore`), work across several in a coordinator, both without `AppModel`; no new
`extension AppModel` file. Async work takes its Session ID, and login, when it starts, never from the selection when it ends.

The transcript's table is in `Transcript/`: a new kind of row goes in `TranscriptRowBuilder`, and whatever changes a row's height goes in
`TranscriptRowHeights.key`. Changes that must not move what's read go through `TranscriptScrollPosition`.
What a row shows is read in `TranscriptRowDecoder`; whether it shows at all is a rule of `TranscriptVisibleRows`.
The code view is in `Code/`: anything shown between lines gets its room, and its place in the order, from `CodeLineRoom`.
The composer is in `Composer/`: a key's rule goes in `ComposerInput`, what sending does in `ComposerSubmission`. A new attachment needs its storage and its
place in the message (`ComposerStore`), a view in `ComposerAttachments`, and its count in `ComposerWaiting`.
The Files tab is in `Files/`: what git says about the tree's rows goes in `FileTreeGitStatus`. Whatever is read for a tab must check it's still the read
the tab waits for (`FilesModel.reads`) before it shows.

What differs between harnesses goes in `Harnesses/` (runners.md, "Harnesses behind the composer"; ADRs 0222, 0223): ask `driver(of:)` or
`has(_:_:)`, never which harness it is.

Sizes come from `Theme` (`@Environment(\.theme)`: spacing, radius, type, controls), never raw numbers;
`DesignTokenTests` fails otherwise. Before building a control, check `Components.swift` and `DesignSystem.swift`
(visual-design.md, "Shared components"); a control needed in a second place moves there (ADR 0075).
