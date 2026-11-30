# ReadModel

JSONL reading, lenient decoding, offsets, rewrite detection. Read [read-model](../../../../docs/architecture/read-model.md)
and [cli-facts](../../../../docs/architecture/cli-facts.md) first. Never write anything under `~/.claude`; open files
read-only. Unknown data becomes `.unsupported`, never an error.
