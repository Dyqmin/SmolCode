# AppUI

App shell, components, view models, Picker, Chip. Read [overview](../../../../docs/architecture/overview.md),
[layouts](../../../../docs/architecture/layouts.md), [commands](../../../../docs/architecture/commands.md) and
[principles](../../../../docs/product/principles.md) first. UI is built from the Layout file via the Component registry, not a
hard-coded hierarchy. Adapt to `StrategyCapabilities`, never to concrete Runner types.

What differs between harnesses goes in `Harnesses/` (runners.md, "Harnesses behind the composer"; ADRs 0222, 0223): ask `driver(of:)` or
`has(_:_:)`, never which harness it is.

Sizes come from `Theme` (`@Environment(\.theme)`: spacing, radius, type, controls), never raw numbers;
`DesignTokenTests` fails otherwise. Before building a control, check `Components.swift` and `DesignSystem.swift`
(visual-design.md, "Shared components"); a control needed in a second place moves there (ADR 0075).
