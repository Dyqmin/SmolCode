import AppCore

/// Byte position in a session's JSONL file. JSONL is append-only in practice; see read-model.md.
public typealias ByteOffset = UInt64

/// Per-session file bookkeeping kept by the index.
public struct TranscriptFileState: Sendable, Equatable {
    public var readOffset: ByteOffset      // how far the index has read
    public var lastSeenOffset: ByteOffset  // where the user last looked (feeds the Catch-up card)
    public var inode: UInt64               // a changed inode means the file was rewritten → rescan
    public var size: UInt64                // a size below readOffset means the file was rewritten → rescan

    public init(readOffset: ByteOffset, lastSeenOffset: ByteOffset, inode: UInt64, size: UInt64) {
        self.readOffset = readOffset
        self.lastSeenOffset = lastSeenOffset
        self.inode = inode
        self.size = size
    }
}

/// One decoded JSONL line. Decoding is lenient: anything unknown becomes `.unsupported`,
/// never a failure. The raw bytes are kept for the debug view.
public enum TranscriptEntry: Sendable {
    case unsupported(type: String?, raw: String)
    // Known cases (user prompt, assistant block, tool result, compaction boundary, title, …)
    // arrive with Milestone 1. Field facts: docs/architecture/cli-facts.md.
}

/// Reads new bytes of one transcript from an offset. Implementations must never write to ~/.claude.
public protocol TranscriptReading: Sendable {
    func read(from offset: ByteOffset) async throws -> (entries: [TranscriptEntry], newOffset: ByteOffset)
}
