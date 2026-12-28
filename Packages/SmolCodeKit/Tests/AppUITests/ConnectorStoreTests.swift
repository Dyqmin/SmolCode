import AppCore
import Foundation
import Runners
import SessionIndex
import Synchronization
import TestFixtures
import Testing
@testable import AppUI

/// `ConnectorStore` by itself (ADR 0232), with a harness's part that answers from memory. No process is started and no page opened.
@MainActor
struct ConnectorStoreTests {
    private final class Control: ConnectorControl {
        var list = [MCPServerStatus(name: "db", state: .connected, origin: .config)]
        /// What happens while it reconnects.
        var whileReconnecting: () async throws -> Void = {}
        var expectsCallback = false
        private(set) var stops = 0

        func status() async throws -> [MCPServerStatus] { list }
        func settledStatus() async throws -> [MCPServerStatus] { list }
        func signIn(_ server: String) async throws -> MCPAuthStart { MCPAuthStart(url: URL(string: "https://example.com/\(server)")!, callbackExpected: expectsCallback) }
        func followSignIn(_ server: String, wanted: () -> Bool, report: ([MCPServerStatus]) -> Void) async -> ConnectorSignInEnd {
            report(list)
            return .signedIn
        }
        private(set) var reconnects = 0
        func reconnect(_ server: String) async throws {
            reconnects += 1
            try await whileReconnecting()
        }
        func needsRestart(after error: any Error) -> Bool { false }
        func stop() async { stops += 1 }
    }

    private final class Part: HarnessConnectors {
        let traits = ConnectorTraits(readingIsFree: true, signsInWithHelper: false, listsChangesAtOnce: true, addScopes: [.user], removeScopes: [.user], transports: [.stdio],
                                     projectFile: "p", defaultPolicy: ("Default", "gearshape"), policyNote: "", beforeStatus: "", notLoaded: "", intro: { $0 })
        let helper = Control()
        var own: Control?
        private(set) var helpersStarted = 0
        /// A helper takes its time to start.
        var held = false
        /// The Sessions that need a restart after a change.
        var restarts: [SessionID] = []
        private(set) var changes: [(place: String, known: [String])] = []

        func storageKey(of account: AccountRecord) -> String { account.key.text }
        func servers(at place: ConnectorPlace) -> [MCPServer] { [] }
        func running(_ id: SessionID) -> (any ConnectorControl)? { own }
        func startHelper(at place: ConnectorPlace, services: RunnerServices) async throws -> (any ConnectorControl)? {
            helpersStarted += 1
            for _ in 0..<1000 where held { try? await Task.sleep(for: .milliseconds(2)) }  // a test that's wrong ends too
            return helper
        }
        func complete(_ status: [MCPServerStatus], from last: [MCPServerStatus], choice: ConnectorChoice) -> [MCPServerStatus] { status }
        func change(_ change: MCPConfigCommand, at place: ConnectorPlace, known: [MCPServerStatus], services: RunnerServices) async throws {
            changes.append((place.key, known.map(\.name)))
        }
        func serversChanged(for account: AccountRecord) async -> [SessionID] { restarts }
        func signInFailure(_ error: any Error) -> String { "failed: \(error)" }
    }

    /// The app around the store.
    @MainActor private final class App {
        let root = FileManager.default.temporaryDirectory.appending(path: "connector-store-\(UUID().uuidString)")
        let defaults = MemoryDefaults(), part = Part()
        let store: ConnectorStore
        var running: [SessionID] = [], stopped: [SessionID] = [], opened: [URL] = [], message: String?

        init() {
            store = ConnectorStore(defaults: defaults, support: root, readsStatuses: false)
            let services = RunnerServices(support: root)
            store.needs = .init(services: { _ in services }, sessions: { [unowned self] in running + [$0.session] },
                                stopIdleProcess: { [unowned self] in stopped.append($0); return true },
                                message: { [unowned self] in message }, show: { [unowned self] in message = $0 })
            store.open = { [unowned self] in opened.append($0) }
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        func place(_ session: String = "a", folder: String = "/repo", account: Int64? = nil) -> ConnectorPlace {
            let login = account.map { AccountRecord(id: $0, harness: .codex, name: "Work", configDir: "/work") } ?? .default(.codex)
            return ConnectorPlace(session: SessionID(session), folder: URL(fileURLWithPath: folder), account: login, connectors: part)
        }
    }

    @Test func aHelperIsStartedByAClickAndStoppedAfter() async {
        let app = App(), place = app.place()
        await app.store.refreshIfRunning(place)
        await app.store.processStarted(at: place)
        await app.store.turnEnded(at: place)
        #expect(app.part.helpersStarted == 0 && app.store.status(at: place) == nil)
        await app.store.check(place)
        #expect(app.part.helpersStarted == 1 && app.part.helper.stops == 1 && app.store.helpers.isEmpty)
        #expect(app.store.summary(at: place) == "1 connector")
        // A Session's own process is asked instead, and stays.
        let own = Control()
        app.part.own = own
        await app.store.check(place)
        #expect(app.part.helpersStarted == 1 && own.stops == 0)
    }

    /// A claude.ai sign-in keeps its helper until Done, Cancel or the app quits.
    @Test func aSignInKeepsItsHelper() async {
        let app = App(), place = app.place()
        await app.store.startSignIn("mail", at: place)
        #expect(app.opened.map(\.lastPathComponent) == ["mail"] && app.store.helpers.count == 1 && app.part.helper.stops == 0)
        // It's the folder's and the Account's.
        #expect(app.store.signIn("mail", at: app.place("b")) != nil)
        #expect(app.store.signIn("mail", at: app.place(folder: "/other")) == nil && app.store.signIn("mail", at: app.place(account: 4)) == nil)
        await app.store.check(place)
        #expect(app.part.helper.stops == 0)
        await app.store.finishSignIn("mail", at: place)
        #expect(app.store.signIns.isEmpty && app.store.helpers.isEmpty && app.part.helper.stops == 1 && app.part.helpersStarted == 1)

        await app.store.startSignIn("mail", at: place)
        await app.store.stopHelpers()
        #expect(app.store.helpers.isEmpty && app.part.helper.stops == 2)
    }

    /// The app quits while one starts: it's stopped as soon as it's there, and none starts after.
    @Test(.timeLimit(.minutes(1))) func quittingStopsAHelperOnItsWay() async {
        let app = App(), place = app.place()
        app.part.held = true
        let check = Task { await app.store.check(place) }
        while app.part.helpersStarted == 0 { await Task.yield() }
        let quit = Task { await app.store.stopHelpers() }
        await Task.yield()
        app.part.held = false
        await quit.value
        #expect(app.part.helper.stops == 1 && app.store.helpers.isEmpty)
        await check.value
        await app.store.startSignIn("mail", at: place)
        #expect(app.part.helpersStarted == 1 && app.part.helper.stops == 1 && app.store.signIns.isEmpty && app.opened.isEmpty && app.message == nil)
    }

    /// Cancel after Done, while the server reconnects: no error shows for a sign-in the user gave up.
    @Test(arguments: [false, true]) func aCancelledSignInStaysCancelled(fails: Bool) async {
        struct Stopped: Error {}
        let app = App(), place = app.place()
        await app.store.startSignIn("mail", at: place)
        app.part.helper.list = [MCPServerStatus(name: "mail", state: .needsAuth, origin: .claudeAI)]
        app.part.helper.whileReconnecting = { [store = app.store] in
            await store.cancelSignIn("mail", at: place)
            if fails { throw Stopped() }
        }
        await app.store.finishSignIn("mail", at: place)
        #expect(app.store.signIns.isEmpty && app.store.helpers.isEmpty && app.part.helper.stops == 1)
    }

    @Test func aFollowedSignInEndsItself() async {
        let app = App(), place = app.place()
        app.part.helper.expectsCallback = true
        app.part.restarts = [SessionID("old")]
        await app.store.startSignIn("db", at: place)
        #expect(app.store.signIns.isEmpty && app.store.helpers.isEmpty && app.stopped == [SessionID("old")])
        #expect(app.store.status(at: place)?.servers.map(\.name) == ["db"])
    }

    /// Switches stop every idle process of the folder; a permission only the Session's. Both are there for the next launch of the app.
    @Test func choicesAreKept() async {
        let app = App(), place = app.place()
        app.running = [SessionID("b")]
        let version = app.store.version
        await app.store.select(.excluding(["db"]), at: place)
        #expect(app.stopped == [SessionID("b"), SessionID("a")] && app.store.version == version + 1)
        app.stopped = []
        await app.store.setPolicy(.block, server: "db", tools: ["a|b", "c"], at: place)
        await app.store.setPolicy(.ask, server: "db", tools: ["c"], at: place)
        #expect(app.stopped == [SessionID("a"), SessionID("a")])
        let later = ConnectorStore(defaults: app.defaults, support: app.root, readsStatuses: false)
        #expect(later.choice(at: place).selection == .excluding(["db"]) && later.choice(at: place).tools == ["db": ["a|b": .block]])
        #expect(later.choice(at: app.place(account: 4)).tools.isEmpty && later.selection(at: app.place(folder: "/other")) == .all)
    }

    @Test func storedStatusesAreReadOnlyWhenAsked() {
        let app = App(), place = app.place()
        app.store.record([MCPServerStatus(name: "db", state: .connected, origin: .config)], at: place)
        #expect(ConnectorStore(defaults: app.defaults, support: app.root, readsStatuses: true).status(at: place)?.servers.count == 1)
        #expect(ConnectorStore(defaults: app.defaults, support: app.root, readsStatuses: false).status(at: place) == nil)
    }

    /// An added server is listed in every folder of the Account it was added to, and of no other.
    @Test func aChangeIsListedForItsAccount() async {
        let app = App(), here = app.place(), there = app.place(folder: "/other"), work = app.place(account: 4)
        for place in [here, there, work] { app.store.record([MCPServerStatus(name: "db", state: .connected, origin: .config)], at: place) }
        #expect(await app.store.change(.add(name: "new", config: ["command": "x"], scope: .user), at: here) == nil)
        #expect(app.part.changes.map(\.place) == [here.key] && app.part.changes.first?.known == ["db"])
        #expect([here, there, work].map { app.store.status(at: $0)?.servers.count } == [2, 2, 1])
        #expect(await app.store.disconnect(MCPServerStatus(name: "db", state: .connected, origin: .config), at: here) == nil)
        #expect(app.store.status(at: here)?.status("db")?.state == .needsAuth && app.store.status(at: there)?.status("db")?.state == .connected)
    }

    /// Two refreshes share the folder's helper: the first to end mustn't stop it under the other.
    @Test func aHelperStaysUntilEveryRefreshIsDone() async {
        let app = App(), place = app.place(), slow = Mutex(true)
        app.part.helper.whileReconnecting = { [part = app.part] in
            guard part.helper.reconnects == 1 else { return }
            for _ in 0..<1000 where slow.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(2)) }
        }
        let first = Task { await app.store.refresh("db", at: place) }
        while app.part.helper.reconnects == 0 { await Task.yield() }
        await app.store.refresh("web", at: place)
        #expect(app.part.helper.stops == 0 && app.store.isChecking(place) && app.store.helpers.count == 1)
        slow.withLock { $0 = false }
        await first.value
        #expect(app.part.helper.stops == 1 && !app.store.isChecking(place) && app.store.helpers.isEmpty && app.message == nil)
    }
}
