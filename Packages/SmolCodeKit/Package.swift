// swift-tools-version: 6.2
// SmolCodeKit: every module of the app. The Xcode app target links only `AppUI`.
// Module map and rules: CLAUDE.md and docs/architecture/overview.md. Module layout: ADR 0024.

import Foundation
import PackageDescription

// The syntax highlighter's Rust side (giallo, ADR 0111) as a binary: a local build from scripts/build-giallo wins
// while it exists (for work on the Rust side); everyone else gets the published zip, so no Rust toolchain is needed.
// scripts/publish-giallo publishes a new zip and rewrites the URL and checksum below.
let gialloLocal = "Rust/GialloFFI/GialloFFI.xcframework"
let gialloFFI: Target = FileManager.default.fileExists(atPath: Context.packageDirectory + "/" + gialloLocal)
    ? .binaryTarget(name: "GialloFFI", path: gialloLocal)
    : .binaryTarget(
        name: "GialloFFI",
        url: "https://github.com/Dyqmin/SmolCode/releases/download/giallo-ffi-3/GialloFFI.xcframework.zip", // giallo-url
        checksum: "23d638d5240d35b56f28e666f9774544ceb3b497f681da4db90339c410116251" // giallo-checksum
    )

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
        // Parakeet speech-to-text on the Neural Engine (ADR 0062). `traits: []`: speech-to-text only, without its
        // TTS, diarization and the prebuilt text-normalization binary.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.3", traits: []),
        // In-app updates from GitHub Releases (ADR 0127).
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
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

        // Syntax highlighting of code blocks and diffs: language detection, highlight spans (giallo, ADR 0111).
        gialloFFI,
        .target(name: "Highlighting", dependencies: ["GialloFFI"], exclude: ["CLAUDE.md"],
                resources: [.copy("Resources/THIRD-PARTY-NOTICES.txt")]),

        // The Files panel's data: listing (git or a walk), tree index, fuzzy filter, reading, watching (ADR 0112).
        .target(name: "Files", dependencies: ["Git"], exclude: ["CLAUDE.md"]),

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
            "CommandSystem", "Layouts", "Diagnostics", "Highlighting", "Git", "Files", "Dictation",
            .product(name: "Markdown", package: "swift-markdown"),
            .product(name: "Sparkle", package: "Sparkle"),
        ], exclude: ["CLAUDE.md"],
        resources: [.copy("Resources/FileIcons"), .copy("Resources/HarnessIcons")]),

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
        .testTarget(name: "FilesTests", dependencies: ["Files", "Git"]),
        .testTarget(name: "DictationTests", dependencies: ["Dictation"]),
        .testTarget(name: "AppUITests", dependencies: ["AppUI", "SessionIndex", "TestFixtures"]),
        // XCTMemoryMetric tests (memory budget, ADR 0012). XCTest, not Swift Testing.
        .testTarget(name: "MemoryTests", dependencies: [
            "AppUI", "AppCore", "Diagnostics", "Files", "Highlighting", "Processes", "ReadModel", "SessionIndex",
        ]),
    ],
    swiftLanguageModes: [.v6]
)
