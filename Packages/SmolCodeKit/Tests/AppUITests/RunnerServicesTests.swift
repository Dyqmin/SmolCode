import Foundation
import Runners
import Testing
@testable import AppUI

/// ADR 0171: a remembered PATH is used at once, then replaced by the shell's.
@MainActor
struct RunnerServicesTests {
    @Test func aRememberedPATHIsReplacedAfterTheFirstStart() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "services-\(UUID().uuidString)")
        let bin = dir.appending(path: "bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func script(_ url: URL, _ text: String) throws {
            try text.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        try script(bin.appending(path: "claude"), "#!/bin/sh\n")
        let shell = dir.appending(path: "shell")
        try script(shell, "#!/bin/sh\nexport PATH='\(bin.path):/new:/bin'\nfor last; do :; done\neval \"$last\"\n")
        ShellPATHFile(directory: dir).save("\(bin.path):/old:/bin", of: shell.path)

        let services = RunnerServices(support: dir, app: ["SHELL": shell.path, "PATH": LoginShellEnvironment.launchdPATH], refreshDelay: .zero)
        #expect(services.environment.source == .app)  // nothing read before the first start
        await services.ready()
        #expect(services.environment.values["PATH"] == "\(bin.path):/old:/bin")
        for _ in 0..<1000 where services.environment.source == .remembered { try await Task.sleep(for: .milliseconds(5)) }
        #expect(services.environment.values["PATH"] == "\(bin.path):/new:/bin", "\(services.environment.note)")
        #expect(await !services.replaceRememberedPATH())
    }
}
