// swift-tools-version: 6.0
//
// LexinemaKit — the native Lexinema package (Swift 6, macOS 14+).
//
// Layering (Phase 0 skeleton; phases 1-7 fill the placeholder targets):
//
//   C interop      CLibMPV · CUchardet · CLexinemaFrameGrabber
//   Phase 1        LexinemaCore · LexinemaDatabase
//   Phase 2        LexinemaSources
//   Phase 3        LexinemaPlayback
//   Phase 4        LexinemaLearning · LexinemaDanmaku · LexinemaScraper
//   Phase 5        LexinemaState · LexinemaUI
//   Product        LexinemaKit = LexinemaUI + LexinemaState
//
// Binary dependencies are the 18 universal (arm64 + x86_64) XCFrameworks in
// ../../Vendor/Frameworks, restored by ../../Scripts/setup_frameworks.sh. They are
// linked through `@rpath` only (install names are `@rpath/<Name>.framework/...`);
// the build-time `-F` search path below never appears in a linked image.
//
//   * `swift test` needs an `-rpath` pointing at the vendor slices because the
//     test executable is not inside an app bundle. That rpath is injected only
//     when LEXINEMA_VENDOR_RPATH=1 (set by Scripts/swift_test.sh), so that
//     `xcodebuild` app builds never pick up a hard-coded /Users/... rpath —
//     Lexinema.app resolves the embedded frameworks through the standard
//     `@executable_path/../Frameworks` rpath instead.
//   * Scripts/setup_frameworks.sh places relative symlinks for each slice's
//     sibling frameworks inside the slice directory (e.g. a `Swresample.framework`
//     link next to `Avformat.framework`), so nested `@rpath/<Name>.framework`
//     dependencies resolve from that one rpath entry.

import Foundation
import PackageDescription

// ---------------------------------------------------------------------------
// Vendor layout

/// Absolute path to Vendor/Frameworks (relative to this Package.swift).
let vendorRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()   // LexinemaKit
    .deletingLastPathComponent()   // Packages
    .deletingLastPathComponent()   // repo root
    .appendingPathComponent("Vendor")
    .appendingPathComponent("Frameworks")

/// The 18 universal XCFrameworks shipped by media_kit_libs_macos_video 1.1.4.
let vendorFrameworkNames: [String] = [
    "Ass", "Avcodec", "Avfilter", "Avformat", "Avutil", "Dav1d", "Freetype",
    "Fribidi", "Harfbuzz", "Mbedcrypto", "Mbedtls", "Mbedx509", "Mpv", "Png16",
    "Swresample", "Swscale", "Uchardet", "Xml2",
]

/// Build-time `-F` search path for one XCFramework slice (macos-arm64_x86_64).
private func slicePath(_ name: String) -> String {
    vendorRoot
        .appendingPathComponent("\(name).xcframework")
        .appendingPathComponent("macos-arm64_x86_64")
        .path
}

/// Linker settings that link `name.xcframework` through `@rpath`.
///
/// * `-F <slice>` is only a build-time search path: each framework's install
///   name inside the binary is `@rpath/<Name>.framework/Versions/A/<Name>`, so
///   the path never ends up in the linked image.
/// * a single `-rpath <slice>` entry is recorded so the dynamically loaded
///   frameworks are resolvable in the non-bundled `swift test` / `swift run`
///   executables. `Scripts/setup_frameworks.sh` places relative symlinks for
///   every sibling framework inside each slice directory, so nested deps
///   (`@rpath/Swresample.framework`, `@rpath/Ass.framework`, ...) resolve
///   from that same entry. One rpath per slice avoids ld's duplicate-rpath
///   warnings when several modules link the same XCFramework slice.
/// * inside `Lexinema.app` all 18 frameworks are embedded in Contents/
///   Frameworks and resolved through the standard `@executable_path/../
///   Frameworks` rpath; the build-time `-F` path is never recorded there.
func vendorLinker(_ name: String, rpathHosts: [String] = []) -> [LinkerSetting] {
    _ = rpathHosts
    let own = slicePath(name)
    // The `-rpath` entry is emitted ONLY for targets built as non-bundled
    // executables/tests (injected via LEXINEMA_VENDOR_RPATH in Scripts/
    // swift_test.sh). Xcode app targets must NOT get the absolute slice
    // paths: inside Lexinema.app the frameworks resolve through the standard
    // `@executable_path/../Frameworks` rpath, and an absolute build-machine
    // path would be a hard-coded /Users/... leftover in the shipped binary.
    var flags: [String] = ["-F", own]
    if ProcessInfo.processInfo.environment["LEXINEMA_VENDOR_RPATH"] == "1" {
        flags += ["-Xlinker", "-rpath", "-Xlinker", own]
    }
    return [.unsafeFlags(flags), .linkedFramework(name)]
}

/// rpath host names kept for readability at the call sites below. Each slice
/// directory is self-contained (sibling symlinks are created by the setup
/// script); the host argument is accepted but no longer needed for rpath
/// resolution.
let ffmpegHost = "Avformat"
let mpvHost = "Mpv"
let uchardetHost = "Uchardet"

// ---------------------------------------------------------------------------
// Target definitions

let cLibMPV = Target.target(
    name: "CLibMPV",
    path: "Sources/CLibMPV",
    publicHeadersPath: "include",
    linkerSettings: vendorLinker("Mpv", rpathHosts: [mpvHost])
)

let cUchardet = Target.target(
    name: "CUchardet",
    path: "Sources/CUchardet",
    publicHeadersPath: "include",
    linkerSettings: vendorLinker("Uchardet", rpathHosts: [uchardetHost])
)

let cFrameGrabber = Target.target(
    name: "CLexinemaFrameGrabber",
    path: "Sources/CLexinemaFrameGrabber",
    publicHeadersPath: "include",
    cSettings: [
        .headerSearchPath("vendor_ffmpeg6_include"),
        .define("_GNU_SOURCE"),
    ],
    linkerSettings:
        vendorLinker("Avformat", rpathHosts: [ffmpegHost])
        + vendorLinker("Avcodec", rpathHosts: [ffmpegHost])
        + vendorLinker("Avutil", rpathHosts: [ffmpegHost])
        + vendorLinker("Swscale", rpathHosts: [ffmpegHost])
)

// --- Swift business modules (Phase 0 placeholders, filled phases 1-7) -----

let core = Target.target(
    name: "LexinemaCore",
    path: "Sources/LexinemaCore",
    resources: [.process("Resources")]
)

let database = Target.target(
    name: "LexinemaDatabase",
    dependencies: ["LexinemaCore"],
    path: "Sources/LexinemaDatabase",
    linkerSettings: [.linkedLibrary("sqlite3")]
)

let sources = Target.target(
    name: "LexinemaSources",
    dependencies: ["LexinemaCore", "LexinemaDatabase"],
    path: "Sources/LexinemaSources"
)

let playback = Target.target(
    name: "LexinemaPlayback",
    dependencies: ["LexinemaCore", "LexinemaDatabase", "LexinemaSources", "CLibMPV", "CLexinemaFrameGrabber"],
    path: "Sources/LexinemaPlayback",
    swiftSettings: [.unsafeFlags(["-Xcc", "-DGL_SILENCE_DEPRECATION"])]
)

let learning = Target.target(
    name: "LexinemaLearning",
    dependencies: ["LexinemaCore", "LexinemaDatabase", "LexinemaSources", "LexinemaPlayback", "CUchardet", "CLexinemaFrameGrabber"],
    path: "Sources/LexinemaLearning"
)

let danmaku = Target.target(
    name: "LexinemaDanmaku",
    dependencies: ["LexinemaCore", "LexinemaDatabase", "LexinemaSources"],
    path: "Sources/LexinemaDanmaku"
)

let scraper = Target.target(
    name: "LexinemaScraper",
    dependencies: ["LexinemaCore", "LexinemaDatabase", "LexinemaSources", "CLexinemaFrameGrabber"],
    path: "Sources/LexinemaScraper"
)

let state = Target.target(
    name: "LexinemaState",
    dependencies: ["LexinemaCore", "LexinemaDatabase", "LexinemaSources", "LexinemaPlayback", "LexinemaLearning", "LexinemaDanmaku", "LexinemaScraper"],
    path: "Sources/LexinemaState"
)

let ui = Target.target(
    name: "LexinemaUI",
    dependencies: ["LexinemaState", "LexinemaCore", "LexinemaDatabase", "LexinemaSources", "LexinemaPlayback", "LexinemaDanmaku", "LexinemaScraper", "LexinemaLearning"],
    path: "Sources/LexinemaUI",
    resources: [.process("Resources")]
)

// --- Test targets ----------------------------------------------------------

let cInteropTests = Target.testTarget(
    name: "CInteropTests",
    dependencies: ["CLibMPV", "CUchardet", "CLexinemaFrameGrabber"],
    path: "Tests/CInteropTests"
)

let coreTests = Target.testTarget(name: "LexinemaCoreTests", dependencies: ["LexinemaCore"], path: "Tests/LexinemaCoreTests")
let databaseTests = Target.testTarget(name: "LexinemaDatabaseTests", dependencies: ["LexinemaDatabase"], path: "Tests/LexinemaDatabaseTests")
let sourcesTests = Target.testTarget(name: "LexinemaSourcesTests", dependencies: ["LexinemaSources"], path: "Tests/LexinemaSourcesTests")
let playbackTests = Target.testTarget(name: "LexinemaPlaybackTests", dependencies: ["LexinemaPlayback"], path: "Tests/LexinemaPlaybackTests")
let learningTests = Target.testTarget(
    name: "LexinemaLearningTests",
    dependencies: ["LexinemaLearning", "LexinemaCore", "LexinemaDatabase", "LexinemaSources", "LexinemaPlayback"],
    path: "Tests/LexinemaLearningTests"
)
let danmakuTests = Target.testTarget(
    name: "LexinemaDanmakuTests",
    dependencies: ["LexinemaDanmaku", "LexinemaCore", "LexinemaDatabase", "LexinemaSources"],
    path: "Tests/LexinemaDanmakuTests"
)
let scraperTests = Target.testTarget(
    name: "LexinemaScraperTests",
    dependencies: ["LexinemaScraper", "LexinemaCore", "LexinemaDatabase", "LexinemaSources"],
    path: "Tests/LexinemaScraperTests"
)
let stateTests = Target.testTarget(
    name: "LexinemaStateTests",
    dependencies: ["LexinemaState", "LexinemaUI", "LexinemaCore", "LexinemaDatabase", "LexinemaSources", "LexinemaPlayback", "LexinemaDanmaku", "LexinemaLearning"],
    path: "Tests/LexinemaStateTests"
)

// ---------------------------------------------------------------------------

let package = Package(
    name: "LexinemaKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        // Single umbrella product: the full native stack (UI + state layers
        // and, transitively, Core/Database/Sources/Playback/Learning/Danmaku/
        // Scraper). The three C interop modules stay package targets used by
        // the Swift modules (LexinemaPlayback/Learning/Scraper) and the
        // CInteropTests target; they are deliberately not listed here because
        // header-only C targets produce no object file, and Xcode 16.4's
        // package integration would try to link a missing <Target>.o for them.
        // App-side self-checks call the C APIs through @_silgen_name.
        .library(name: "LexinemaKit", targets: ["LexinemaUI", "LexinemaState"]),
    ],
    targets: [
        cLibMPV,
        cUchardet,
        cFrameGrabber,
        core,
        database,
        sources,
        playback,
        learning,
        danmaku,
        scraper,
        state,
        ui,
        cInteropTests,
        coreTests,
        databaseTests,
        sourcesTests,
        playbackTests,
        learningTests,
        danmakuTests,
        scraperTests,
        stateTests,
    ],
    swiftLanguageModes: [.v6]
)
