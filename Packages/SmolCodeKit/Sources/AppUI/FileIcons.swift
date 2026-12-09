import AppKit

/// File-type icons for the Files panel: the JetBrains New UI set (`Resources/FileIcons`, licence in its NOTICE.txt),
/// full-colour 16 pt SVGs, most with a light and a `_dark` drawing. Chosen by file name, then extension; anything
/// unknown gets the generic file.
enum FileIcons {
    /// The icon's file stem in `Resources/FileIcons` for a file name.
    static func stem(for fileName: String) -> String {
        let name = fileName.lowercased()
        switch name {
        case "makefile", "gnumakefile": return "makefile"
        case "cmakelists.txt": return "cmake"
        case "dockerfile", "containerfile", ".dockerignore": return "docker"
        case "go.mod": return "gomod"
        case "go.sum": return "goSum"
        case "go.work": return "goWork"
        case ".gitignore", ".gitattributes", ".gitmodules", ".gitkeep": return "gitignore"
        case ".editorconfig", ".npmrc", ".nvmrc", ".prettierrc", ".browserslistrc": return "config"
        default: break
        }
        if name.hasPrefix(".eslintrc") || name.hasPrefix("eslint.config.") { return "eslint" }
        if name.hasPrefix("dockerfile.") || name.hasPrefix("docker-compose.") || name.hasPrefix("compose.y") { return "docker" }
        if name.hasPrefix(".env") { return "config" }
        switch (name as NSString).pathExtension {
        case "ts", "mts", "cts": return "typeScript"
        case "tsx", "jsx": return "tsx"
        case "js", "mjs", "cjs": return "javaScript"
        case "json", "jsonc", "json5": return "json"
        case "css", "scss", "sass", "less": return "css"
        case "swift": return "swift"
        case "py", "pyi": return "python"
        case "rb": return "ruby"
        case "rs": return "rustFile"
        case "go": return "go"
        case "java": return "java"
        case "kt", "kts": return "kotlin"
        case "scala", "sc": return "scala"
        case "php": return "php"
        case "c": return "c"
        case "cc", "cpp", "cxx", "c++", "mm": return "cpp"
        case "h", "hh", "hpp", "hxx": return "h"
        case "cs": return "csharp"
        case "dart": return "dart"
        case "ex", "exs": return "elixir"
        case "erl", "hrl": return "erlang"
        case "gleam": return "gleam"
        case "hs": return "haskell"
        case "lua": return "lua"
        case "zig": return "zig"
        case "vue": return "vueJs"
        case "graphql", "gql": return "graphql"
        case "tf", "tfvars": return "terraform"
        case "hcl": return "hcl"
        case "toml": return "toml"
        case "cmake": return "cmake"
        case "sh", "bash", "zsh", "fish": return "shell"
        case "md", "markdown", "txt", "rst": return "text"
        case "png", "jpg", "jpeg", "gif", "svg", "webp", "heic", "ico", "icns", "bmp", "tiff": return "image"
        case "ttf", "otf", "woff", "woff2": return "font"
        case "yaml", "yml", "ini", "plist", "xml", "conf", "cfg", "properties", "lock", "xcconfig", "entitlements": return "config"
        default: return "anyType"
        }
    }

    /// A file's icon. With no `dark`, it draws the light or dark version for the appearance it's drawn in (AppKit);
    /// SwiftUI passes its color scheme.
    @MainActor static func image(for fileName: String, dark: Bool? = nil) -> NSImage { icon(stem(for: fileName), dark: dark) }

    /// The folder icon, like `image(for:dark:)`.
    @MainActor static func folder(dark: Bool? = nil) -> NSImage { icon("folder", dark: dark) }

    private struct Pair { let light: NSImage; let dark: NSImage; let dynamic: NSImage }
    @MainActor private static var cache: [String: Pair] = [:]

    @MainActor private static func icon(_ stem: String, dark: Bool?) -> NSImage {
        let pair = cache[stem] ?? {
            let light = load(stem) ?? load("anyType") ?? NSImage()
            let darkImage = load(stem + "_dark") ?? light
            // Drawn on demand, so it follows the appearance it's drawn in (the code theme's tone, ADR 0126).
            nonisolated(unsafe) let both = (light, darkImage)
            let dynamic = NSImage(size: light.size, flipped: false) { rect in
                let isDark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                (isDark ? both.1 : both.0).draw(in: rect)
                return true
            }
            let made = Pair(light: light, dark: darkImage, dynamic: dynamic)
            cache[stem] = made
            return made
        }()
        switch dark {
        case nil: return pair.dynamic
        case true?: return pair.dark
        case false?: return pair.light
        }
    }

    private static func load(_ stem: String) -> NSImage? {
        Bundle.module.url(forResource: stem, withExtension: "svg", subdirectory: "FileIcons").flatMap(NSImage.init(contentsOf:))
    }
}
