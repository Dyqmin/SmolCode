import AppCore
import Foundation
import SwiftUI
import Testing
@testable import Layouts

struct SpringTests {
    @Test func reduceMotionDisablesTheSpring() {
        let spring = Theme.default.spring
        #expect(spring.animation(reduceMotion: true) == nil)
        #expect(spring.caAnimation(keyPath: "position", reduceMotion: true) == nil)
        #expect(spring.animation(reduceMotion: false) != nil)
    }

    @Test func springDoesNotOvershoot() {
        // A slight overshoot, never a bounce (ADR 0044).
        #expect((0.75...0.85).contains(Theme.default.spring.dampingRatio))
    }

    @Test func swiftUIAndCoreAnimationShareThePhysics() throws {
        let spring = Theme.default.spring
        let ca = try #require(spring.caAnimation(keyPath: "opacity", reduceMotion: false))
        #expect(ca.mass == spring.mass && ca.stiffness == spring.stiffness && ca.damping == spring.damping)
        #expect(ca.settlingDuration < 1)
    }

    @MainActor @Test func motionSettingsAnimateRunsBodyInstantlyUnderReduceMotion() {
        let motion = MotionSettings(reduceMotion: true)
        var ran = false
        motion.animate { ran = true }
        #expect(ran)
    }
}

struct LayoutDecodingTests {
    @Test func bundledDefaultLayoutDecodes() {
        let file = LayoutFile.bundledDefault
        #expect(file.schemaVersion == 1)
        #expect(file.root.componentIDs == [.topBar, .sessionList, .sessionHeader, .catchUpCard, .transcript, .terminal, .planView, .composer, .environmentCard, .diffView, .filesPanel, .sideChat])
    }

    @Test func asideDecodesWithItsIdAndRoundTrips() throws {
        let json = #"{"schemaVersion":1,"root":{"kind":"aside","id":"card","base":{"component":"transcript"},"aside":{"component":"environmentCard"}}}"#
        let file = try LayoutFile.decode(Data(json.utf8)).get()
        #expect(file.root == .aside(id: "card", base: .component(.transcript, params: [:]), aside: .component(.environmentCard, params: [:])))
        #expect(try LayoutFile.decode(JSONEncoder().encode(file)).get() == file)
    }

    @Test func roundTripsThroughJSON() throws {
        let data = try JSONEncoder().encode(LayoutFile.bundledDefault)
        #expect(try LayoutFile.decode(data).get() == LayoutFile.bundledDefault)
    }

    @Test func unknownKindBecomesInvalidNodeButTheRestDecodes() throws {
        let json = #"{"schemaVersion":1,"root":{"kind":"stack","children":[{"kind":"carousel"},{"component":"transcript","params":{"dense":true}},42]}}"#
        let file = try LayoutFile.decode(Data(json.utf8)).get()
        guard case .stack(.vertical, let children, _, _) = file.root else { Issue.record("not a stack"); return }
        #expect(children.count == 3)
        #expect(children[0] == .invalid(reason: "unknown node kind \"carousel\""))
        #expect(children[1] == .component(.transcript, params: ["dense": .bool(true)]))
        if case .invalid = children[2] {} else { Issue.record("a non-object node must be invalid") }
    }

    @Test func panelsAndStackSpacingDecodeFromTokenNames() throws {
        let json = #"{"schemaVersion":1,"root":{"kind":"stack","axis":"horizontal","spacing":"m","padding":"s","children":[{"kind":"panel","child":{"component":"transcript"}}]}}"#
        let file = try LayoutFile.decode(Data(json.utf8)).get()
        #expect(file.root == .stack(axis: .horizontal, children: [.panel(child: .component(.transcript, params: [:]))], spacing: "m", padding: "s"))
        #expect(Spacing().named("m") == 12 && Spacing().named("bogus") == 0 && Spacing().named(nil) == 0)
    }

    @Test func badFilesAreErrorsNotCrashes() {
        #expect(throws: LayoutFile.LoadError.self) { try LayoutFile.decode(Data("not json".utf8)).get() }
        let wrongVersion = #"{"schemaVersion":99,"root":{"component":"transcript"}}"#
        #expect(throws: LayoutFile.LoadError.unsupportedSchemaVersion(99)) { try LayoutFile.decode(Data(wrongVersion.utf8)).get() }
    }

    @Test func jsonSchemaIsGeneratedFromCode() throws {
        let schema = LayoutJSONSchema.make(componentIDs: [.transcript, .composer])
        #expect(schema["required"] == .array([.string("schemaVersion"), .string("root")]))
        let data = try JSONEncoder().encode(schema)
        #expect(String(decoding: data, as: UTF8.self).contains("toggle"))
    }
}

@MainActor
struct ComponentRegistryTests {
    @Test func unknownComponentRendersAPlaceholder() {
        let registry = ComponentRegistry()
        registry.register(.transcript, title: "Transcript") { _ in Text("t") }
        #expect(registry.registered == [.transcript])
        // An unknown ID still produces a view (the placeholder), never a crash.
        _ = registry.view(for: "nope", params: [:])
    }

    @Test func paramsReachTheFactory() {
        let registry = ComponentRegistry()
        var seen: ComponentContext?
        registry.register(.composer, title: "Composer", parameters: ["placeholder"]) { ctx in
            let _ = { seen = ctx }()
            Text("c")
        }
        _ = registry.view(for: .composer, params: ["placeholder": .string("Ask")])
        #expect(seen?.string("placeholder") == "Ask")
    }
}

@MainActor
struct LayoutStoreTests {
    private func tempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "layouts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func noUserFileUsesTheBundledDefault() throws {
        let store = LayoutStore(folder: try tempFolder())
        #expect(store.source == .bundled)
        #expect(store.lastError == nil)
        #expect(store.layout == .bundledDefault)
    }

    @Test func userFileOverridesAndABadOneFallsBack() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LayoutStore(folder: folder)
        try Data(#"{"schemaVersion":1,"root":{"component":"transcript"}}"#.utf8).write(to: store.userFile)
        store.reload()
        #expect(store.layout.root == .component(.transcript, params: [:]))
        #expect(store.source == .user(store.userFile))

        try Data("{ broken".utf8).write(to: store.userFile)
        store.reload()
        #expect(store.layout == .bundledDefault)
        #expect(store.lastError != nil)
    }

    @Test func editingTheFileHotReloads() async throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LayoutStore(folder: folder)
        store.startWatching()
        defer { store.stopWatching() }
        try await Task.sleep(for: .milliseconds(300))
        try Data(#"{"schemaVersion":1,"root":{"component":"debugPanel"}}"#.utf8).write(to: store.userFile)
        for _ in 0..<50 where store.layout.root != .component(.debugPanel, params: [:]) {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(store.layout.root == .component(.debugPanel, params: [:]))
    }
}

@MainActor
struct ToggleStateTests {
    @Test func toggleDefaultsToFirstChild() {
        let t = ToggleState()
        #expect(t.selected("mainSurface") == 0)
        t.select(1, in: "mainSurface")
        #expect(t.selected("mainSurface") == 1)
    }
}

@Test func themeDecodesLenientlyAndDefaultsToInk() throws {
    let json = #"{"readableWidth": 640}"#
    let theme = try JSONDecoder().decode(Theme.self, from: Data(json.utf8))
    #expect(theme.readableWidth == 640)
    #expect(theme.surface == .ink)
    #expect(theme.spring == Theme.default.spring)
    let roundTrip = try JSONDecoder().decode(Theme.self, from: JSONEncoder().encode(Theme(spring: theme.spring, surface: .system)))
    #expect(roundTrip.surface == .system)
}

/// The readable column stays centered and moves left only as far as it must to clear an aside card (ADR 0103).
@MainActor
struct AsideColumnShiftTests {
    @Test func centeredWhileItClearsTheCardThenPushedLeft() {
        let theme = Theme.default
        let column = theme.readableWidth + theme.spacing.xl * 2
        let reserve: CGFloat = 330
        // Wide: centered column already clears the card.
        #expect(AsideContainer.columnShift(width: column + 2 * reserve + 100, reserve: reserve, theme: theme) == 0)
        // In between: shifted just enough (right edge at the card's left edge).
        let w = column + 2 * reserve - 100
        let p = AsideContainer.columnShift(width: w, reserve: reserve, theme: theme)
        #expect(p == 100)
        #expect(abs((w - p + column) / 2 - (w - reserve)) < 1)
        // Narrow: the column fills what's left of the card.
        #expect(AsideContainer.columnShift(width: column + reserve - 50, reserve: reserve, theme: theme) == reserve)
    }
}
