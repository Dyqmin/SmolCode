import Foundation
import Testing
@testable import AppUI

@MainActor struct ShellModeTests {
    @Test func pathsRelativeToTheSessionFolder() {
        #expect(ShellPaths.relative("/r/web/src", to: "/r") == "web/src")
        #expect(ShellPaths.relative("/r", to: "/r") == nil)
        #expect(ShellPaths.relative("/rx/a", to: "/r") == nil)
        #expect(ShellPaths.isInside("/r/a", "/r") && ShellPaths.isInside("/r", "/r") && !ShellPaths.isInside("/", "/r"))
        #expect(ShellPaths.quoted("web/src") == "web/src")
        #expect(ShellPaths.quoted("my dir") == "'my dir'")
    }

    @Test func aCommandInASubfolderTellsTheModelWhere() {
        let here = ShellCommand(command: "ls", folder: "/r", root: "/r")
        #expect(here.run.command == "ls")
        let sub = ShellCommand(command: "npm test", folder: "/r/packages/web app", root: "/r")
        #expect(sub.run.command == "cd 'packages/web app' && npm test")
    }

    @Test func elapsedTimesReadShort() {
        #expect(ShellRunView.elapsed(0.42) == "0.4s")
        #expect(ShellRunView.elapsed(12.9) == "12s")
        #expect(ShellRunView.elapsed(185) == "3m 05s")
    }
}
