// swift-tools-version: 6.2
// SmolCodeKit: every module of the app. The Xcode app target links only `AppUI`.
// Module map and rules: CLAUDE.md and docs/architecture/overview.md. Module layout: ADR 0024.

import PackageDescription

let package = Package(
    name: "SmolCodeKit",
    // Minimum macOS 26 (ADR 0022).
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "AppUI", targets: ["AppUI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.0"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.99.4"),
        // Markdown for transcript rows (roadmap step 5).
        .package(url: "https://github.com/swiftlang/swift-markdown", from: "0.8.0"),
        // Syntax highlighting (M2 step 26, ADR 0034): tree-sitter and a starter set of grammars.
        .package(url: "https://github.com/ChimeHQ/SwiftTreeSitter", from: "0.25.0"),
        // Python and JavaScript 0.25 drop their external scanner from the build (their manifests test for
        // `src/scanner.c` with a relative path); 0.23 lists it.
        .package(url: "https://github.com/tree-sitter/tree-sitter-python", .upToNextMinor(from: "0.23.6")),
        .package(url: "https://github.com/tree-sitter/tree-sitter-javascript", .upToNextMinor(from: "0.23.1")),
        .package(url: "https://github.com/tree-sitter/tree-sitter-typescript", from: "0.23.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-json", from: "0.24.8"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-bash", from: "0.25.1"),
        // Its plain tags lack the generated parser; the "-with-generated-files" tags have it.
        .package(url: "https://github.com/alex-pinkus/tree-sitter-swift", exact: "0.7.4-with-generated-files"),
        // Parakeet speech-to-text on the Neural Engine (ADR 0062). `traits: []`: speech-to-text only, without its
        // TTS, diarization and the prebuilt text-normalization binary.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.3", traits: []),
    ],
    // Each module folder has a CLAUDE.md for agents; it is excluded from the build.
    targets: [
        // Shared value types. No dependencies.
        .target(name: "AppCore", exclude: ["CLAUDE.md"]),

        // JSONL reading, lenient decoding, offsets. Never writes to ~/.claude.
        .target(name: "ReadModel", dependencies: ["AppCore"], exclude: ["CLAUDE.md"]),

        // GRDB schema, incremental indexing, FTS5, Workspaces.
        .target(name: "SessionIndex", dependencies: [
            "AppCore", "ReadModel",
            .product(name: "GRDB", package: "GRDB.swift"),
        ], exclude: ["CLAUDE.md"]),

        // posix_spawn wrapper, process groups, Marker, Ledger, audit, reaper.
        .target(name: "Processes", dependencies: ["AppCore"], exclude: ["CLAUDE.md"]),

        // SessionRunner, Strategies, session lock.
        .target(name: "Runners", dependencies: [
            "AppCore", "Processes",
            .product(name: "SwiftTerm", package: "SwiftTerm"),
        ], exclude: ["CLAUDE.md"]),

        // Command registry, discovery of custom commands, skills and plugins.
        .target(name: "CommandSystem", dependencies: ["AppCore"], exclude: ["CLAUDE.md"]),

        // Component registry, Layout files, theme tokens (incl. the spring).
        .target(name: "Layouts", dependencies: ["AppCore"], exclude: ["CLAUDE.md"],
                resources: [.process("Resources")]),

        // tree-sitter highlighting of code blocks and diffs: language detection, highlight spans.
        .target(name: "Highlighting", dependencies: [
            .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
            .product(name: "TreeSitterPython", package: "tree-sitter-python"),
            .product(name: "TreeSitterJavaScript", package: "tree-sitter-javascript"),
            .product(name: "TreeSitterTypeScript", package: "tree-sitter-typescript"),
            .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
            .product(name: "TreeSitterBash", package: "tree-sitter-bash"),
            .product(name: "TreeSitterSwift", package: "tree-sitter-swift"),
        ], exclude: ["CLAUDE.md"], resources: [.copy("Resources/queries"), .copy("Resources/QUERIES-LICENSES.txt")]),

        // Speaking into the composer: microphone, speech engines, cleanup (ADR 0062).
        .target(name: "Dictation", dependencies: [
            .product(name: "FluidAudio", package: "FluidAudio"),
        ], exclude: ["CLAUDE.md"]),

        // A new Session's branch: current branch, branch list, switch, worktrees.
        .target(name: "Git", exclude: ["CLAUDE.md"]),

        // Memory footprint, process view.
        .target(name: "Diagnostics", dependencies: ["AppCore", "Processes"], exclude: ["CLAUDE.md"]),

        // App shell and components. The only module the app target imports.
        .target(name: "AppUI", dependencies: [
            "AppCore", "ReadModel", "SessionIndex", "Processes", "Runners",
            "CommandSystem", "Layouts", "Diagnostics", "Highlighting", "Git", "Dictation",
            .product(name: "Markdown", package: "swift-markdown"),
        ], exclude: ["CLAUDE.md"]),

        // Synthetic fixtures from scripts/make-fixtures, shared by test targets.
        .target(name: "TestFixtures", path: "Tests/Fixtures", exclude: ["README.md"],
                resources: [.copy("Resources")]),

        .testTarget(name: "AppCoreTests", dependencies: ["AppCore"]),
        .testTarget(name: "ReadModelTests", dependencies: ["ReadModel", "TestFixtures"]),
        .testTarget(name: "SessionIndexTests", dependencies: ["SessionIndex", "TestFixtures"]),
        .testTarget(name: "ProcessesTests", dependencies: ["Processes"]),
        .testTarget(name: "RunnersTests", dependencies: [
            "Runners", "Processes", "TestFixtures", .product(name: "SwiftTerm", package: "SwiftTerm"),
        ]),
        .testTarget(name: "CommandSystemTests", dependencies: ["CommandSystem", "TestFixtures"]),
        .testTarget(name: "LayoutsTests", dependencies: ["Layouts"]),
        .testTarget(name: "HighlightingTests", dependencies: ["Highlighting"]),
        .testTarget(name: "GitTests", dependencies: ["Git"]),
        .testTarget(name: "DictationTests", dependencies: ["Dictation"]),
        .testTarget(name: "AppUITests", dependencies: ["AppUI", "SessionIndex", "TestFixtures"]),
        // XCTMemoryMetric tests (memory budget, ADR 0012). XCTest, not Swift Testing.
        .testTarget(name: "MemoryTests", dependencies: [
            "AppUI", "AppCore", "Diagnostics", "Processes", "ReadModel", "SessionIndex",
        ]),
    ],
    swiftLanguageModes: [.v6]
)
