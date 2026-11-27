import Testing
@testable import ReadModel

@Test func fileStateHoldsBothOffsets() {
    let state = TranscriptFileState(readOffset: 10, lastSeenOffset: 4, inode: 1, size: 10)
    #expect(state.lastSeenOffset <= state.readOffset)
}
