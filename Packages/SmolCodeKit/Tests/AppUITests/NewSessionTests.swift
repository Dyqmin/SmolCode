import SwiftUI
import AppKit
import AppCore
import Foundation
@testable import SessionIndex
import TestFixtures
import Testing
@testable import AppUI

/// New Sessions and their folders (ADR 0047). Nothing is launched: the draft is committed directly.
@MainActor
struct NewSessionTests {
    private func makeModel() async throws -> (AppModel, URL) {
        let support = FileManager.default.temporaryDirectory.appending(path: "new-\(UUID().uuidString)")
        let model = try AppModel(paths: AppPaths(claudeProjects: Fixtures.claudeHome.appending(path: "projects"), support: support),
                                 inMemoryIndex: true, defaults: MemoryDefaults())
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
        let ws = try model.workspaces.create(name: "W", repos: [])
        model.workspaces.switchTo(ws.id!)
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

    /// ADR 0185: each Workspace preselects its own last folder, never one of another Workspace.
    @Test func eachWorkspacePreselectsItsOwnFolder() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let paths = ["shop", "api", "blog"].map { support.appending(path: $0).path }
        let shop = try model.workspaces.create(name: "Shop", repos: Array(paths[0...1]))
        let blog = try model.workspaces.create(name: "Blog", repos: [paths[2]])
        let empty = try model.workspaces.create(name: "Empty", repos: [])
        func preselected(in ws: WorkspaceRecord) -> String? {
            model.drafts.preselectedFolder(in: ws.id!).map { PathNormalizer.normalize($0.path) }
        }
        #expect(preselected(in: shop) == PathNormalizer.normalize(paths[0]))  // nothing picked: its first folder

        model.workspaces.switchTo(shop.id!)
        model.newSessionFromTopBar()
        model.setDraftFolder(URL(fileURLWithPath: paths[1]), for: try #require(model.selectedSessionID))
        #expect(preselected(in: shop) == PathNormalizer.normalize(paths[1]))
        #expect(preselected(in: blog) == PathNormalizer.normalize(paths[2]))  // not the one picked in Shop
        #expect(preselected(in: empty) == nil)

        // No folder is a pick too, and stays in its Workspace.
        model.workspaces.switchTo(blog.id!)
        model.newSessionFromTopBar()
        model.setDraftFolder(nil, for: try #require(model.selectedSessionID))
        #expect(preselected(in: blog) == nil)
        #expect(preselected(in: shop) == PathNormalizer.normalize(paths[1]))
    }

    /// Right after a switch the selected record is still the last Session's: a new Session must not show its changes.
    @Test func aNewSessionDoesNotShowTheLastSessionsChanges() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let known = SessionID(Fixtures.manifest.sessions["basic"]!)
        model.select(known)
        for _ in 0..<200 where model.selectedSession == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.selectedSession?.id == known.rawValue)
        await model.loadChanges()
        try #require(model.changes.totals?.files ?? 0 > 0)
        model.startNewSession(folder: support)
        await model.loadChanges()
        #expect(model.changes.totals?.files ?? 0 == 0)
    }

    /// Rename Session… opens its dialog on the window with the name filled in, and the open Session takes the new one (ADR 0187).
    @Test func renamingTheOpenSession() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let id = SessionID(Fixtures.manifest.sessions["basic"]!)
        model.select(id)
        for _ in 0..<200 where model.selectedSession == nil { try await Task.sleep(for: .milliseconds(10)) }
        _ = try model.workspaces.create(name: "Client X", repos: [])  // the sidebar's data is watched from here on
        let original = try #require(model.selectedSessionName)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Color.clear.modifier(SessionRenameAlert(model: model)))
        window.orderFrontRegardless()
        defer { window.close() }
        func dialog() async throws -> (fields: [String], buttons: [String]) {
            model.startRenaming(id)
            for _ in 0..<200 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
            try await Task.sleep(for: .milliseconds(400))
            let sheet = try #require(window.attachedSheet)
            func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
            let views = all(try #require(sheet.contentView))
            let found = (views.compactMap { ($0 as? NSTextField).flatMap { $0.isEditable ? $0.stringValue : nil } },
                         views.compactMap { ($0 as? NSButton)?.title }.filter { !$0.isEmpty })
            window.endSheet(sheet)
            model.renamingSession = nil
            for _ in 0..<200 where window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(10)) }
            return found
        }
        let first = try await dialog()
        #expect(first.fields == [original])
        #expect(!first.buttons.contains("Use Original Name"))

        model.renameSession(id, to: "Checkout bug")
        for _ in 0..<200 where model.selectedSessionName != "Checkout bug" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.selectedSessionName == "Checkout bug" && model.title(of: id) == "Checkout bug")
        let second = try await dialog()
        #expect(second.fields == ["Checkout bug"])
        #expect(second.buttons.contains("Use Original Name"))
    }

    @Test func noFolderGetsAScratchFolderAndTheNoFolderSection() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let ws = try model.workspaces.create(name: "W", repos: [])
        model.workspaces.switchTo(ws.id!)
        model.startNewSession(folder: nil)
        let id = try #require(model.selectedSessionID)
        model.commitDraft(id)
        #expect(assignment(model, id).section?.name == DraftStore.noFolderSectionName)
        let scratch = try #require(model.drafts.newSessions[id])
        #expect(scratch.path.hasPrefix(model.paths.scratch.path))
        #expect(FileManager.default.fileExists(atPath: scratch.path))
        #expect(!model.drafts.folderChoices(in: model.workspaces.currentID).contains { $0.hasPrefix(model.paths.scratch.path) })
    }

    @Test func aSectionsPlusUsesAndRemembersItsFolder() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let ws = try model.workspaces.create(name: "W", repos: [])
        model.workspaces.switchTo(ws.id!)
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

    @Test func importFollowsTheNewSessionRule() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let m = Fixtures.manifest
        let ws = try model.workspaces.create(name: "W", repos: [m.cwds["repoA"]!])
        model.workspaces.switchTo(ws.id!)
        let search = SessionSearchModel(app: model, scope: .unsorted)
        search.refresh()
        await search.settled()
        func session(_ cwd: String) -> SearchableSession {
            SearchableSession(summary: SessionSummary(id: UUID().uuidString, title: "t", firstPrompt: nil, cwd: cwd, lastActivityAt: nil,
                                                      entrypointsSeen: nil, cacheTTL: nil, lastResponseAt: nil,
                                                      cacheHitRatio: nil, rootUuid: nil, bornAt: nil),
                              workspaceId: nil, sectionId: nil)
        }
        // Inside a repo of this Workspace: that repo's Section.
        guard case .section(let sec) = search.importTarget(for: session(m.cwds["repoA"]! + "/sub")) else { Issue.record("no section"); return }
        #expect(sec.repoPath == PathNormalizer.normalize(m.cwds["repoA"]!))
        // A folder this Workspace doesn't have: a new Section for it, never a guess.
        #expect(search.importTarget(for: session("/elsewhere/tool")) == .newFolderSection("/elsewhere/tool"))
        // No-folder Sessions, ours or the desktop app's.
        #expect(search.importTarget(for: session(model.paths.scratch.path + "/2026-11-27-abc")) == .noFolder)
        #expect(search.importTarget(for: session("/Users/x/Library/Application Support/Claude/scratch-workspaces/a/b")) == .noFolder)

        let outside = session("/elsewhere/tool")
        search.importDefault(outside)
        let filed = try #require(try model.store.assignment(of: outside.summary.sessionID))
        let section = try #require(try model.store.sections(of: ws.id!).first { $0.id == filed.sectionId })
        #expect(section.name == "tool" && section.kind == .repo)
    }

    /// ADR 0046: opening an Unsorted Session from search puts it in this Workspace, so the sidebar shows it.
    @Test func openingAnUnsortedSessionImportsIt() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let m = Fixtures.manifest
        let ws = try model.workspaces.create(name: "W", repos: [m.cwds["repoA"]!])
        model.workspaces.switchTo(ws.id!)
        let search = SessionSearchModel(app: model, scope: .unsorted)
        search.refresh()
        await search.settled()
        let basic = try #require(search.sessions.first { $0.summary.sessionID == SessionID(m.sessions["basic"]!) })
        #expect(basic.workspaceId == nil)

        search.open(basic)
        let filed = try #require(try model.store.assignment(of: basic.summary.sessionID))
        #expect(filed.workspaceId == ws.id)
        #expect(model.selectedSessionID == basic.summary.sessionID && model.sessionSearch == nil)
    }

    /// Return right after typing waits for the results of what was typed.
    @Test func returnOpensAResultOfTheCurrentQuery() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let ws = try model.workspaces.create(name: "W", repos: [])
        model.workspaces.switchTo(ws.id!)
        let search = SessionSearchModel(app: model, scope: .unsorted)
        #expect(search.shownQuery == nil)  // nothing is read, and "No Sessions here" doesn't show, before `refresh`
        search.refresh()
        await search.settled()
        let first = try #require(search.highlightedResult), wanted = try #require(search.sessions.last { $0.id != first.id && $0.summary.name == nil })
        try model.store.renameSession(wanted.summary.sessionID, to: "Quokka zebra")

        let next = SessionSearchModel(app: model, scope: .unsorted)
        next.refresh()
        await next.settled()
        for text in ["q", "qu", "quokka z"] { next.query = text }
        #expect(!next.results.isEmpty && next.shownQuery == "")  // the last results stay until the new ones are in
        #expect(next.openHighlighted())
        #expect(model.selectedSessionID != wanted.summary.sessionID)
        await next.settled()
        #expect(next.shownQuery == "quokka z" && next.results.map(\.id) == [wanted.id])
        #expect(model.selectedSessionID == wanted.summary.sessionID)
    }

    /// Arrow keys pressed before the results are in act as if pressed after: each stops at the ends of the list.
    @Test func arrowKeysWaitInOrder() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let search = SessionSearchModel(app: model, scope: .all)
        search.refresh()
        search.move(-1)
        search.move(1)
        await search.settled()
        try #require(search.results.count > 1)
        #expect(search.highlighted == search.results[1].id)
    }

    /// ADR 0049: a fork made here joins its parent's Section; one made elsewhere isn't pulled in.
    @Test func aForkMadeHereJoinsItsParentsSection() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let m = Fixtures.manifest
        let ws = try model.workspaces.create(name: "W", repos: [])
        model.workspaces.switchTo(ws.id!)
        let review = try model.store.createSection(named: "Review", in: ws.id!)
        let parent = SessionID(m.sessions["basic"]!)
        model.workspaces.moveSession(parent, toSection: review.id!)

        await model.forks.fork(parent)
        let fork = try #require(model.selectedSessionID)
        #expect(fork != parent)
        model.commitDraft(fork)
        #expect(assignment(model, fork).section?.id == review.id)
        // A later move by the user isn't undone by the next launch.
        model.workspaces.removeSession(fork)
        model.commitDraft(fork)
        #expect(try model.store.assignment(of: fork) == nil)
    }

    /// ADR 0176: the fork's row can be in the index before its lines are; the preview knows what it copied.
    @Test func aForksOriginShowsBeforeItsLinesAreIndexed() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let parent = SessionID(Fixtures.manifest.sessions["basic"]!), source = try #require(model.transcriptURL(of: parent))
        await model.forks.fork(parent)
        let fork = try #require(model.selectedSessionID)
        for _ in 0..<400 where model.transcript?.rows.isEmpty != false { try await Task.sleep(for: .milliseconds(5)) }
        let file = support.appending(path: "\(fork.rawValue).jsonl")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: file)
        try await model.store.db.write { db in
            try db.execute(sql: "INSERT INTO session (id, path, encodedFolder, size, inode, mtime) VALUES (?, ?, 'f', 0, 0, 0)",
                           arguments: [fork.rawValue, file.path])
        }
        for _ in 0..<400 where model.transcript?.preview != nil { try await Task.sleep(for: .milliseconds(5)) }
        let shown = try #require(model.transcript)
        #expect(shown.preview == nil && shown.forkOrigin?.parent == parent && shown.forkOrigin?.copiedPrompts.isEmpty == false)
    }

    /// ADR 0175: a fork runs on its Session's model, as a side chat does.
    @Test func aForkRunsOnItsParentsModel() async throws {
        let (model, support) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: support) }
        let parent = SessionID(Fixtures.manifest.sessions["basic"]!)
        model.harnesses.claude.storeSessionModel("sonnet", for: parent)
        await model.forks.fork(parent)
        let fork = try #require(model.selectedSessionID)
        #expect(fork != parent && model.harnesses.claude.sessionModel(fork) == "sonnet")
        #expect(model.harnesses.claude.launchArguments(for: fork, terminal: false).starts(with: ["--model", "sonnet"]))
    }
}

/// Esc in the composer is layered: an open chrome popover (the Workspace menu) closes first, and
/// only then does Esc stop a turn.
@MainActor
struct EscLayeringTests {
    @Test func escClosesAChromePopoverBeforeItCanInterrupt() throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "esc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        let model = try AppModel(paths: AppPaths(claudeProjects: support.appending(path: "projects"), support: support),
                                 inMemoryIndex: true, defaults: MemoryDefaults())
        #expect(!model.workspaces.closeSwitcher())
        model.workspaces.showSwitcher = true
        #expect(model.workspaces.closeSwitcher())
        #expect(!model.workspaces.showSwitcher)
    }
}
