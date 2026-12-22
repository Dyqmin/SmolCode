import AppCore
import Foundation

/// A named set of Theme tokens (ADR 0089): a bundled preset or a user's file. The file holds only the tokens it
/// changes; everything else comes from `Theme.base`, so a preset stays small and survives new tokens.
///
/// ```jsonc
/// {"name": "Geist replies", "theme": {"fonts": {"reply": "Geist", "replyMono": "Geist Mono"}}}
/// ```
public struct ThemePreset: Sendable, Identifiable, Equatable {
    /// The file's name without `theme-` and `.json` ("jetbrains-islands", "classic", or the user's file name).
    public let id: String
    public let name: String
    public let theme: Theme
    public let isBundled: Bool

    private struct File: Decodable {
        var name: String?
        var theme: Theme?
    }

    /// Lenient like Layout files: a missing token takes the base's; an unreadable file is nil.
    public static func decode(_ data: Data, id: String, isBundled: Bool) -> ThemePreset? {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        return ThemePreset(id: id, name: file.name ?? id, theme: file.theme ?? .base, isBundled: isBundled)
    }

    public static let fallback = ThemePreset(id: ThemeStore.defaultPresetID, name: "JetBrains Islands", theme: .default, isBundled: true)

    /// One bundled preset, without reading the others.
    static func bundled(_ id: String) -> ThemePreset? {
        let name = "theme-\(id)"
        guard let url = Bundle.module.url(forResource: name, withExtension: "json")
                ?? Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Themes"),
              let data = try? Data(contentsOf: url) else { return nil }
        return decode(data, id: id, isBundled: true)
    }
}

/// The theme presets: bundled ones (`Resources/Themes/theme-*.json`) and the user's
/// (`<Application Support>/<app>/Themes/*.json`, hot-reloaded). Which one is in use is the app's setting.
@MainActor @Observable
public final class ThemeStore {
    /// ADR 0186. The preset with the id "default" is Stone, the default until then.
    nonisolated public static let defaultPresetID = "jetbrains-islands"
    /// The preset drawn with macOS's colors and Liquid Glass (ADR 0124), the old System appearance.
    nonisolated public static let macOSPresetID = "macos"
    /// The UserDefaults key of the preset in use.
    nonisolated public static let selectionKey = "themePreset"
    /// The UserDefaults key of the code theme's preset (ADR 0125): `inheritID`, or a preset's id.
    nonisolated public static let codeSelectionKey = "codeThemePreset"
    /// The UserDefaults key of the code views' appearance (ADR 0126): `inheritID`, or an `AppearanceMode`.
    nonisolated public static let codeAppearanceKey = "codeAppearance"
    /// The code theme's and code appearance's default: the app's.
    nonisolated public static let inheritID = "inherit"

    public private(set) var presets: [ThemePreset] = [ThemePreset.fallback]
    /// User files that didn't decode, by file name (shown in the debug view).
    public private(set) var errors: [String] = []

    public let folder: URL
    @ObservationIgnored private var watcher: FolderWatcher?

    public init(folder: URL) {
        self.folder = folder
        reload()
    }

    public static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: AppIdentity.supportFolderName).appending(path: "Themes")
    }

    /// The preset with `id`, or the default when it's gone (a deleted user file).
    public func preset(_ id: String) -> ThemePreset {
        presets.first { $0.id == id } ?? presets.first { $0.id == Self.defaultPresetID } ?? .fallback
    }

    public func reload() {
        var found = Self.bundled()
        var errors: [String] = []
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for url in files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let id = "user:" + url.deletingPathExtension().lastPathComponent
            if let data = try? Data(contentsOf: url), let preset = ThemePreset.decode(data, id: id, isBundled: false) {
                found.append(preset)
            } else {
                errors.append(url.lastPathComponent)
            }
        }
        if presets != found { presets = found }
        if self.errors != errors { self.errors = errors }
    }

    /// The bundled presets, the default first. Resources are flattened into the bundle, hence the prefix.
    static func bundled() -> [ThemePreset] {
        let urls = (Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? [])
            + (Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: "Themes") ?? [])
        var presets: [ThemePreset] = []
        for url in urls {
            let base = url.deletingPathExtension().lastPathComponent
            guard base.hasPrefix("theme-"), let data = try? Data(contentsOf: url) else { continue }
            let id = String(base.dropFirst("theme-".count))
            if !presets.contains(where: { $0.id == id }), let p = ThemePreset.decode(data, id: id, isBundled: true) {
                presets.append(p)
            }
        }
        presets.sort { ($0.id == defaultPresetID ? 0 : 1, $0.name) < ($1.id == defaultPresetID ? 0 : 1, $1.name) }
        return presets.isEmpty ? [.fallback] : presets
    }

    /// Starts hot reload of the user folder (ours, under Application Support).
    public func startWatching() {
        guard watcher == nil else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        watcher = FolderWatcher(folder: folder) { [weak self] in
            Task { @MainActor in self?.reload() }
        }
    }
}
