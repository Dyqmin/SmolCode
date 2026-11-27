import Testing
@testable import CommandSystem

@Test func builtInsCanStartAsTerminalFallback() {
    let registry = CommandRegistry()
    registry.register(CommandEntry(name: "doctor", source: .builtIn, handler: .terminalFallback))
    #expect(registry.entries["doctor"]?.handler == .terminalFallback)
}
