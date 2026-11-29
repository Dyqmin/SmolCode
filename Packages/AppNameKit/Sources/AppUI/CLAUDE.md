# AppUI

App shell, components, view models, Picker, Chip. Read [overview](../../../../docs/architecture/overview.md),
[layouts](../../../../docs/architecture/layouts.md), [commands](../../../../docs/architecture/commands.md) and
[principles](../../../../docs/product/principles.md) first. UI is built from the Layout file via the Component registry, not a
hard-coded hierarchy. Adapt to `StrategyCapabilities`, never to concrete Runner types.

Sizes come from `Theme` (`@Environment(\.theme)`: spacing, radius, type, controls), never raw numbers;
`DesignTokenTests` fails otherwise. Before building a control, check `Components.swift` and `DesignSystem.swift`
(visual-design.md, "Shared components"); a control needed in a second place moves there (ADR 0075).
