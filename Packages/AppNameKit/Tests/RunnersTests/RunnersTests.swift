import AppCore
import Testing
@testable import Runners

@MainActor
@Test func terminalRunnerAdvertisesOnlyTheTerminalCapability() {
    #expect(EmbeddedTerminalRunner().capabilities == .embeddedTerminal)
}

@MainActor
@Test func headlessRunnerHasTheNativeCapabilities() {
    #expect(HeadlessRunner().capabilities == [.streamingDeltas, .nativeApprovals, .nativeComposer])
}
