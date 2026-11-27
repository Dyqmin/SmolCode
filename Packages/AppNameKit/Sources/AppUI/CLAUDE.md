# AppUI

App shell, components, view models, Picker, Chip. Read [overview](../../../../docs/architecture/overview.md),
[layouts](../../../../docs/architecture/layouts.md), [commands](../../../../docs/architecture/commands.md) and
[principles](../../../../docs/product/principles.md) first. UI is built from the Layout file via the Component registry, not a
hard-coded hierarchy. Adapt to `StrategyCapabilities`, never to concrete Runner types.
