# AppCore

Shared value types used across modules: `SessionID`, `AttentionState`, `StrategyCapabilities`, `RunnerState`, `JSONValue`,
`AppIdentity`. No dependencies and no behavior. Keep it small: a type belongs here only if two or more modules
need it. Doc: [overview](../../../../docs/architecture/overview.md). Terms: [glossary](../../../../docs/product/glossary.md).
