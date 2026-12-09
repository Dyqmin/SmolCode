import AppKit

/// File-type icons for the Files panel: JetBrains' New UI icons from two Zed themes merged (`Resources/FileIcons`,
/// sources and licences in its NOTICE.txt), full-colour 16 pt SVGs, most with a light and a `_dark` drawing. Chosen by file name, then extension; anything
/// unknown gets the generic file.
enum FileIcons {
    /// The icon's file stem in `Resources/FileIcons` for a file name.
    static func stem(for fileName: String) -> String {
        let name = fileName.lowercased()
        switch name {
        case "makefile", "gnumakefile": return "makefile"
        case "cmakelists.txt": return "cmake"
        case "dockerfile", "containerfile": return "docker"
        case "go.mod": return "go_mod"
        case "go.sum": return "go_sum"
        case "go.work": return "go_work"
        case "package.json", "package-lock.json", "npm-shrinkwrap.json", ".npmrc": return "npm"
        case "yarn.lock", ".yarnrc", ".yarnrc.yml": return "yarn"
        case "angular.json", ".angular-cli.json": return "angular"
        case "deno.json", "deno.jsonc": return "deno"
        case "phpunit.xml", "phpunit.xml.dist": return "php_unit"
        case ".gitignore", ".gitattributes", ".gitmodules", ".gitkeep": return "gitignore"
        case ".dockerignore", ".npmignore", ".prettierignore", ".eslintignore", ".stylelintignore": return "ignored"
        case ".editorconfig": return "editorconfig"
        case ".jshintrc": return "jshint"
        case ".nvmrc", ".prettierrc", ".browserslistrc": return "config"
        case "manifest.mf": return "manifest"
        default: break
        }
        if name.hasPrefix(".eslintrc") || name.hasPrefix("eslint.config.") { return "eslint" }
        if name.hasPrefix(".stylelintrc") || name.hasPrefix("stylelint.config.") { return "stylelint" }
        if name.hasPrefix("jest.config.") || name.hasPrefix("jest.setup.") { return "jest" }
        if name.hasPrefix("karma.conf.") { return "karma" }
        if name.hasPrefix("next.config.") { return "nextjs" }
        if name.hasPrefix("nuxt.config.") { return "nuxt" }
        if name.hasPrefix("openapi.") || name.hasPrefix("swagger.") { return "open_api" }
        if name.hasPrefix("docker-compose.") || name.hasPrefix("compose.y") { return "docker_compose" }
        if name.hasPrefix("dockerfile.") || name.hasSuffix(".dockerfile") { return "docker" }
        if name.hasPrefix(".env") { return "env" }
        // Tests: name.test.ts, name.spec.ts and the like.
        let parts = name.split(separator: ".")
        if parts.count >= 3, ["test", "spec"].contains(parts[parts.count - 2]) {
            switch parts[parts.count - 1] {
            case "ts", "mts", "cts": return "ts_test"
            case "tsx": return "tsx_test"
            case "js", "mjs", "cjs": return "js_test"
            case "jsx": return "jsx_test"
            default: break
            }
        }
        switch (name as NSString).pathExtension {
        case "ts", "mts", "cts": return "typescript"
        case "tsx": return "tsx"
        case "jsx": return "jsx"
        case "js", "mjs", "cjs": return "javascript"
        case "json", "jsonc", "json5": return "json"
        case "html", "htm": return "html"
        case "xhtml": return "xhtml"
        case "css", "less": return "css"
        case "scss", "sass": return "sass"
        case "vue": return "vue"
        case "astro": return "astro"
        case "hbs", "handlebars", "mustache": return "handlebars"
        case "swift": return "swift"
        case "m": return "m"
        case "py", "pyi": return "python"
        case "rb": return "ruby"
        case "rs": return "rust"
        case "go": return "go"
        case "java": return "java"
        case "class": return "java_class"
        case "jsp": return "jsp"
        case "jspx": return "jspx"
        case "kt", "kts": return "kotlin"
        case "scala", "sc": return "scala"
        case "groovy", "gradle": return "groovy"
        case "php": return "php"
        case "pl", "pm": return "perl"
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
        case "nix": return "nix"
        case "coffee": return "coffeescript"
        case "as": return "actionscript"
        case "graphql", "gql": return "graphql"
        case "prisma": return "prisma"
        case "sql": return "sql"
        case "sqlite", "db": return "storages"
        case "tf", "tfvars": return "terraform"
        case "hcl": return "hcl"
        case "toml": return "toml"
        case "yaml", "yml": return "yaml"
        case "xml", "plist", "xib", "storyboard", "entitlements": return "xml"
        case "xsd": return "xsd"
        case "wsdl": return "wsdl"
        case "idl": return "idl"
        case "properties", "ini", "conf", "cfg", "xcconfig": return "properties"
        case "lock": return "config"
        case "cmake": return "cmake"
        case "mk": return "makefile"
        case "feature": return "cucumber"
        case "http", "rest": return "api"
        case "uml", "puml", "plantuml": return "diagram"
        case "sh", "bash", "zsh", "fish": return "shell"
        case "md", "markdown", "mdx": return "markdown"
        case "txt", "rst", "log": return "text"
        case "csv", "tsv": return "csv"
        case "diff", "patch": return "patch"
        case "zip", "jar", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz": return "archive"
        case "png", "jpg", "jpeg", "gif", "svg", "webp", "heic", "ico", "icns", "bmp", "tiff": return "image"
        case "ttf", "otf", "woff", "woff2": return "font"
        default: return "any_type"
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
            let light = load(stem) ?? load("any_type") ?? NSImage()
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

    /// Some SVGs say 40 or 64 units; every icon is drawn at 16 pt.
    private static func load(_ stem: String) -> NSImage? {
        guard let url = Bundle.module.url(forResource: stem, withExtension: "svg", subdirectory: "FileIcons"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 16, height: 16)  // raw: the set's icon size
        return image
    }
}
