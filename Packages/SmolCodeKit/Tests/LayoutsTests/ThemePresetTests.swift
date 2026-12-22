import AppKit
import Foundation
import Testing
@testable import Layouts

/// Theme presets and font tokens (ADR 0089).
@MainActor
struct ThemePresetTests {
    @Test func bundledPresetsLoadWithTheDefaultFirst() {
        let presets = ThemeStore.bundled()
        #expect(presets.first?.id == "jetbrains-islands")
        #expect(presets.first?.theme == Theme.default)  // ADR 0186
        #expect(presets.first { $0.id == "default" }?.name == "Stone")
        #expect(presets.first { $0.id == "default" }?.theme == Theme.base)
        #expect(presets.contains { $0.id == "geist-replies" })
        let classic = presets.first { $0.id == "classic" }
        #expect(classic?.theme.fonts.chrome == FontTokens.system)
        // Only the tokens a preset names change.
        #expect(classic?.theme.spacing == Theme.base.spacing)
        #expect(classic?.theme.palette == Theme.base.palette)
        let mono = presets.first { $0.id == "monochrome" }
        #expect(mono?.theme.palette.accent == "#F4F4F5")
        #expect(Theme.base.palette.window == "#1C1A17")  // ADR 0098
        #expect(presets.first { $0.id == "amber" }?.theme.palette.accent == "#E9A23B")
    }

    /// Colors read outside a view start in the default theme too, before the app sets one (ADR 0186).
    @Test func everythingStartsInTheDefaultTheme() {
        #expect(Theme.current == Theme.default)
        #expect(Palette.current == Theme.default.palette)
        #expect(SyntaxColors.color(for: "keyword") == NSColor(hex: "#CF8E6D"))
    }

    /// Light ink (ADR 0102): the preset's light palette replaces the dark one; missing colors take the stone light.
    @Test func lightInkTakesThePresetsLightPalette() throws {
        let light = Theme.base.resolved(tone: .light)
        #expect(light.palette == Palette.light)
        #expect(!light.isDarkInk)
        #expect(Theme.base.resolved(tone: .dark).palette == Theme.base.palette)
        let macOS = try #require(ThemeStore.bundled().first { $0.id == ThemeStore.macOSPresetID })
        #expect(macOS.theme.resolved(tone: .light).palette == Theme.base.palette)  // system surface: no light palette
        let mono = try #require(ThemeStore.bundled().first { $0.id == "monochrome" })
        #expect(mono.theme.resolved(tone: .light).palette.window == "#F4F4F5")
        let data = Data(##"{"theme": {"lightPalette": {"accent": "#FF0000"}}}"##.utf8)
        let partial = try #require(ThemePreset.decode(data, id: "x", isBundled: false)).theme.lightPalette
        #expect(partial.accent == "#FF0000")
        #expect(partial.window == Palette.light.window)
    }

    /// Code colors by role (ADR 0123): ink only, a missing role takes its parent's, then none (the system color).
    @Test func syntaxColorsComeFromTheInkPaletteWithParentFallback() throws {
        let islands = try #require(ThemeStore.bundled().first { $0.id == "jetbrains-islands" })
        #expect(islands.theme.palette.syntax["keyword"] == "#CF8E6D")
        #expect(islands.theme.resolved(tone: .light).palette.syntax["keyword"] == "#0033B3")
        #expect(Theme.base.palette.syntax.isEmpty)
        defer { Theme.current = .default }
        Theme.current = islands.theme.resolved(tone: .dark)
        #expect(SyntaxColors.color(for: "string.special") == NSColor(hex: "#6AAB73"))
        #expect(SyntaxColors.color(for: "label") == nil)
        var onSystem = islands.theme.resolved(tone: .dark)
        onSystem.surface = .system
        Theme.current = onSystem
        #expect(SyntaxColors.color(for: "keyword") == nil)
    }

    /// ADR 0124: the surface comes from the preset; Appearance is dark, light or the system's.
    @Test func theMacOSPresetDrawsTheSystemSurface() throws {
        let presets = ThemeStore.bundled()
        #expect(presets.first { $0.id == ThemeStore.macOSPresetID }?.theme.surface == .system)
        #expect(presets.filter { $0.id != ThemeStore.macOSPresetID }.allSatisfy { $0.theme.surface == .ink })
        #expect(AppearanceMode.system.tone(system: .light) == .light)
        #expect(AppearanceMode.dark.tone(system: .light) == .dark)
    }

    @Test func oldAppearanceSettingsMigrateOnce() throws {
        let name = "migrate-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        // The old System surface becomes the macOS preset, following the system.
        defaults.set("system", forKey: "surfaceStyle")
        defaults.set("jetbrains-islands", forKey: ThemeStore.selectionKey)
        AppearanceMode.migrate(defaults)
        #expect(defaults.string(forKey: ThemeStore.selectionKey) == ThemeStore.macOSPresetID)
        #expect(defaults.string(forKey: AppearanceMode.key) == "system")
        #expect(defaults.object(forKey: "surfaceStyle") == nil)
        // Ink keeps its preset and tone.
        defaults.removeObject(forKey: AppearanceMode.key)
        defaults.set("ink", forKey: "surfaceStyle")
        defaults.set("light", forKey: "inkTone")
        defaults.set("amber", forKey: ThemeStore.selectionKey)
        AppearanceMode.migrate(defaults)
        #expect(defaults.string(forKey: AppearanceMode.key) == "light")
        #expect(defaults.string(forKey: ThemeStore.selectionKey) == "amber")
        #expect(defaults.object(forKey: "inkTone") == nil)
    }

    /// ADR 0125: code in the Files panel and Find in Files takes the code theme's colors, the app's while it inherits.
    @Test func theCodeThemeHasItsOwnSyntaxColors() throws {
        let islands = try #require(ThemeStore.bundled().first { $0.id == "jetbrains-islands" })
        defer { Theme.current = .default; Theme.code = nil }
        Theme.current = .base.resolved(tone: .dark)
        Theme.code = nil
        #expect(SyntaxColors.color(for: "keyword", scope: .code) == nil)  // inherits Stone: system colors
        Theme.code = islands.theme.resolved(tone: .dark)
        #expect(SyntaxColors.color(for: "keyword", scope: .code) == NSColor(hex: "#CF8E6D"))
        #expect(SyntaxColors.color(for: "keyword", scope: .app) == nil)
        Theme.current = islands.theme.resolved(tone: .light)
        Theme.code = nil
        #expect(SyntaxColors.color(for: "keyword", scope: .code) == NSColor(hex: "#0033B3"))
    }

    @Test func theDefaultKeepsRepliesOnTheSystemFont() {
        #expect(Theme.default.fonts.reply == FontTokens.system)
        #expect(Theme.default.fonts.chrome == "Geist")
    }

    @Test func userPresetsAreReadAndBadFilesReported() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "themes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(##"{"name": "Mine", "theme": {"palette": {"accent": "#FF0000"}}}"##.utf8).write(to: dir.appending(path: "mine.json"))
        try Data("not json".utf8).write(to: dir.appending(path: "broken.json"))
        let store = ThemeStore(folder: dir)
        #expect(store.preset("user:mine").theme.palette.accent == "#FF0000")
        #expect(store.errors == ["broken.json"])
        #expect(store.preset("gone").id == ThemeStore.defaultPresetID)
    }

    @Test func bundledFontsResolveAndUnknownFamiliesFallBack() {
        #expect(FontFamily.nsFont("Geist", size: 13).familyName == "Geist")
        #expect(FontFamily.nsFont("Geist Mono", size: 13).familyName == "Geist Mono")
        #expect(FontFamily.nsFont("JetBrains Mono", size: 13).familyName == "JetBrains Mono")
        #expect(FontFamily.nsFont("JetBrains Mono", size: 13, weight: .semibold).fontName.contains("SemiBold"))
        #expect(FontTokens().chromeMono == "JetBrains Mono")
        #expect(FontFamily.nsFont("Geist", size: 13, weight: .semibold).fontName.contains("SemiBold"))
        let fallback = FontFamily.nsFont("No Such Font", size: 13)
        #expect(fallback.familyName == NSFont.systemFont(ofSize: 13).familyName)
    }
}
