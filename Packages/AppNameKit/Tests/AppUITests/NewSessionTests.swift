import AppCore
import Foundation
import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

/// New Sessions and their folders (ADR 0047). Nothing is launched: the draft is committed directly.
@MainActor
struct NewSessionTests {
    private func makeModel() async throws -> (AppModel, URL) {
        let support = FileManager.default.temporaryDirectory.appending(path: "new-\(UUID().uuidString)")
        let model = try AppModel(paths: AppPaths(claudeProjects: Fixtures.claudeHome.appending(path: "projects"), support: support),
                                 inMemoryIndex: true)
        await model.indexInBackground()
        return (model, support)
    }

    private func assignment(_ model: AppModel, _ id: SessionID) -> (section: SectionRecord?, manual: Bool) {
        let a = try? model.store.assignment(of: id)
        let section = a.flatMap { a in (try? model.store.sections(of: a.workspaceId))?.first { $0.id == a.sectionId } }
        return (section, a?.manual ?? false)
    }

    @Test func topBarSessionWithAFolderGetsTheFoldersSectionAndIsPreselectedNextTime() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let ws = try model.createWorkspace(name: "W", repos: [])
        model.switchWorkspace(ws.id!)
        let folder = support.appending(path: "client-app")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        model.startNewSession(folder: nil)
        let id = try #require(model.selectedSessionID)
        model.setDraftFolder(folder, for: id)
        model.commitDraft(id)
        let first = assignment(model, id)
        #expect(first.section?.name == "client-app" && first.section?.kind == .repo && first.manual)

        // The next top bar Session preselects it, and lands in the same Section.
        model.newSessionFromTopBar()
        let next = try #require(model.selectedSessionID)
        #expect(model.drafts[next]?.folder?.path == folder.path)
        model.commitDraft(next)
        #expect(assignment(model, next).section?.id == first.section?.id)
        #expect(try model.store.sections(of: ws.id!).count == 1)
    }

    @Test func noFolderGetsAScratchFolderAndTheNoFolderSection() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let ws = try model.createWorkspace(name: "W", repos: [])
        model.switchWorkspace(ws.id!)
        model.startNewSession(folder: nil)
        let id = try #require(model.selectedSessionID)
        model.commitDraft(id)
        #expect(assignment(model, id).section?.name == AppModel.noFolderSectionName)
        let scratch = try #require(model.newSessions[id])
        #expect(scratch.path.hasPrefix(model.paths.scratch.path))
        #expect(FileManager.default.fileExists(atPath: scratch.path))
        #expect(!model.folderChoices().contains { $0.hasPrefix(model.paths.scratch.path) })
    }

    @Test func aSectionsPlusUsesAndRemembersItsFolder() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let ws = try model.createWorkspace(name: "W", repos: [])
        model.switchWorkspace(ws.id!)
        let custom = try model.store.createSection(named: "Ideas", in: ws.id!)
        let folder = support.appending(path: "proto")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        model.newSession(inSection: custom)
        let id = try #require(model.selectedSessionID)
        #expect(model.drafts[id]?.folder == nil)  // nothing remembered yet
        model.setDraftFolder(folder, for: id)
        model.commitDraft(id)
        #expect(assignment(model, id).section?.id == custom.id)

        let remembered = try #require(try model.store.sections(of: ws.id!).first { $0.id == custom.id })
        #expect(remembered.defaultFolder == PathNormalizer.normalize(folder.path))
        model.newSession(inSection: remembered)
        #expect(model.drafts[try #require(model.selectedSessionID)]?.folder?.path == PathNormalizer.normalize(folder.path))
    }
}
