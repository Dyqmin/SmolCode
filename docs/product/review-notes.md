# Review notes (Milestone 1)

Things built differently from the [requirements](requirements.md), the [roadmap](roadmap.md) or an ADR,
plus open questions, collected while M1 is built without per-step check-ins. Review them together; each one
that's accepted turns into a doc update or an ADR, then gets removed from this list.

## Step 1: ReadModel reader

1. **`TranscriptEntry.unsupported` holds an offset, not the raw text.** Keeping the raw text would hold
   2 MB lines in memory. The debug view reads the bytes on demand (`rawLine(at:)`). This matches the
   `unsupported_entry(sessionId, offset, type)` table. [read-model](../architecture/read-model.md) is updated.
2. **`TranscriptReading` is synchronous** (the scaffold had `async throws`). File reads block anyway, and
   the callers (index, transcript view model) choose their own background executor.
3. **The metadata level skips every `attachment` line**, not "most". Nothing the index needs lives only in
   attachments. If one turns out to be needed, it gets sniffed by `attachment.type` instead.
4. **`JSONValue` lives in AppCore.** It's used for tool inputs (ReadModel) and the control channel
   (Runners).
5. **Branch:** your M1 brief named branch `m1`, but only `main` exists and the saved rule is to commit to
   `main`. Everything is on `main`.

## Step 2: SessionIndex

1. **Cold indexing is two passes** (quick head + tail, then a full metadata pass on idle) instead of the
   head + tail read alone. The full pass is needed for FTS5 anyway and took 3.3 s on the real corpus, so
   every Session ends up fully indexed shortly after the first launch.
2. **Extra `session` columns** beyond the sketch: `lastPrompt`, `entrypointsSeen` (per-Session billing
   label), `lastCacheWriteAt` (Cache ring), `relocated`. `prompt` also stores `cwd` (for M2's "filter by
   project").
3. **Rows are keyed by session ID, not path**, and paths are symlink-resolved (`/var` vs `/private/var`).
