# Runners

`SessionRunner` and Strategies, session lock, the Runner-owned terminal view. Read [runners](../../../../docs/architecture/runners.md)
first. Never parse terminal output. The UI must see only `capabilities`, not concrete types.
