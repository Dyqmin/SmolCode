import AppCore
import Foundation
import Runners
import TestFixtures
import Testing
@testable import AppUI

/// `!` commands by Session, apart from the selection (ADR 0232).
@MainActor
struct ShellCommandStoreTests {
    private let a = SessionID("a"), b = SessionID("b")

    /// Without services: nothing here may ask for a process.
    private func store(_ defaults: UserDefaults = MemoryDefaults()) -> ShellCommandStore {
        ShellCommandStore(defaults: defaults, services: { Issue.record("asked for a process"); return nil }, onLongCommandEnd: {})
    }

    @Test func historyKeepsTheLast200AndEachOnce() {
        let defaults = MemoryDefaults()
        defaults.set(["old", "ls"], forKey: "shellHistory")
        let shell = store(defaults)
        #expect(shell.history == ["old", "ls"])
        shell.run(" old ", for: a, in: nil)
        shell.run("  ", for: a, in: nil)
        #expect(shell.history == ["ls", "old"])
        for i in 0..<200 { shell.run("echo \(i)", for: a, in: nil) }
        #expect(shell.history.count == 200 && shell.history.first == "echo 0" && shell.history.last == "echo 199")
        #expect(store(defaults).history == shell.history)
        // Running one again isn't typing it.
        shell.rerun(command: "echo 5", for: a, in: nil)
        #expect(shell.history.last == "echo 199")
    }

    @Test func oneThatDidntRunGoesWithNoPrompt() {
        let shell = store()
        shell.run("vim x", for: a, in: "/tmp")
        shell.run("ls", for: a, in: nil)
        shell.run("top", for: b, in: "/tmp")
        #expect(shell.commands(of: a).map(\.command) == ["vim x", "ls"])
        #expect(shell.commands(of: a).allSatisfy { if case .notRun = $0.state { true } else { false } })
        #expect(shell.attached(to: a).isEmpty)
        #expect(shell.take(into: "Hello", for: a) == "Hello")
        #expect(shell.commands(of: a).isEmpty && shell.commands(of: b).count == 1 && shell.commands(of: nil).isEmpty)
    }

    /// With real shells: a `cd` is followed inside the folder and undone outside it, for its own Session.
    @Test(.timeLimit(.minutes(1))) func aCommandsOutputAndFolderAreItsSessions() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "shell-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "sub"), withIntermediateDirectories: true)
        let services = RunnerServices(support: root.appending(path: "support"))
        let shell = ShellCommandStore(defaults: MemoryDefaults(), services: { services }, onLongCommandEnd: {})
        func ended(_ command: ShellCommand) async throws {
            while command.isRunning { try await Task.sleep(for: .milliseconds(10)) }
            try await Task.sleep(for: .milliseconds(50))  // the folder is read right after
        }
        shell.run("cd sub && echo here", for: a, in: root.path)
        let first = try #require(shell.commands(of: a).first)
        try await ended(first)
        #expect(first.stdout == "here\n" && shell.attached(to: a).map(\.id) == [first.id] && shell.attached(to: b).isEmpty)
        #expect(shell.workingFolder(of: a, in: root.path).hasSuffix("/sub") && shell.workingFolder(of: b, in: root.path) == root.path)

        // Again: in the first one's place, where the shell is now.
        shell.rerun(first.id, in: { $0 == a ? root.path : nil })
        let again = try #require(shell.commands(of: a).first)
        #expect(shell.commands(of: a).count == 1 && again.id != first.id && again.folder.hasSuffix("/sub"))
        try await ended(again)

        shell.run("cd /", for: a, in: root.path)
        let left = try #require(shell.commands(of: a).last)
        try await ended(left)
        #expect(left.note != nil && shell.workingFolder(of: a, in: root.path) == root.path)

        // One still running stays for the next prompt; removing it stops it.
        shell.run("echo go; sleep 30", for: a, in: root.path)
        let running = try #require(shell.commands(of: a).last)
        #expect(shell.take(into: "Hello", for: a).hasSuffix("Hello"))
        #expect(shell.commands(of: a).map(\.id) == [running.id])
        while running.stdout.isEmpty, running.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        shell.remove(running.id)
        #expect(shell.commands(of: a).isEmpty)
        try await ended(running)
    }
}
