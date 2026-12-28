import AppCore
import Foundation
import TestFixtures
import Testing
@testable import AppUI

/// Files of a Session whose folder is in `/private/tmp`: paths come with and without `/private`.
@MainActor
struct RelativePathTests {
    @Test func aPathIsBelowItsFolder() {
        #expect(RelativePath.of("/r/web/src", in: "/r") == "web/src" && RelativePath.of("/r/web/src", in: "/r/") == "web/src")
        #expect(RelativePath.of("/r", in: "/r") == nil && RelativePath.of("/r/", in: "/r") == nil)
        #expect(RelativePath.of("/rx/a", in: "/r") == nil)
        #expect(RelativePath.of("/a", in: "/") == "a" && RelativePath.of("/", in: "/") == nil)
    }

    /// Of files that don't exist too: a deleted file is still a change.
    @Test func privateMakesNoDifference() {
        for (path, folder) in [("/private/tmp/no-repo/a/b.js", "/private/tmp/no-repo"), ("/tmp/no-repo/a/b.js", "/private/tmp/no-repo"),
                               ("/private/tmp/no-repo/a/b.js", "/tmp/no-repo")] {
            #expect(RelativePath.of(path, in: folder) == "a/b.js")
        }
        #expect(RelativePath.of("/elsewhere/b.js", in: "/private/tmp/no-repo") == nil)
    }

    @Test(arguments: ["/private/tmp", "/tmp"])
    func aReplysLinkOpensInAFolderUnderPrivateTmp(_ top: String) throws {
        let name = "RelativePathTests-\(UUID().uuidString)"
        let folder = URL(fileURLWithPath: "/private/tmp/\(name)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder.appending(path: "a.swift"))
        let support = folder.appending(path: "support")
        let model = try AppModel(paths: AppPaths(claudeProjects: support.appending(path: "projects"), support: support),
                                 inMemoryIndex: true, defaults: MemoryDefaults())
        let id = model.startNewSession(folder: URL(fileURLWithPath: "\(top)/\(name)"))
        #expect(model.selectedSessionID == id)
        #expect(model.linkedFile(try #require(URL(string: "a.swift#L12")))?.line == 12)
        #expect(model.linkedFile(try #require(URL(string: "/private/tmp/\(name)/a.swift"))) != nil)
        #expect(model.linkedFile(try #require(URL(string: "/tmp/\(name)/a.swift"))) != nil)
        #expect(model.linkedFile(try #require(URL(string: "/private/tmp/\(name)-other/a.swift"))) == nil)
    }
}
