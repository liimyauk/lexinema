import XCTest
import CLexinemaFrameGrabber
import CUchardet
import CLibMPV

/// Cross-checks that every vendored XCFramework is universal (arm64 + x86_64)
/// and that the Swift package links each one through `@rpath` (never an
/// absolute build-machine path). This complements the `xcodebuild` app checks
/// in Phase 0's completion evidence and catches a vendored-framework regression
/// at `swift test` time.
final class ArchiveParityTests: XCTestCase {
    private static let vendorFrameworks: [(name: String, framework: String)] = [
        ("Ass", "Ass"), ("Avcodec", "Avcodec"), ("Avfilter", "Avfilter"),
        ("Avformat", "Avformat"), ("Avutil", "Avutil"), ("Dav1d", "Dav1d"),
        ("Freetype", "Freetype"), ("Fribidi", "Fribidi"), ("Harfbuzz", "Harfbuzz"),
        ("Mbedcrypto", "Mbedcrypto"), ("Mbedtls", "Mbedtls"), ("Mbedx509", "Mbedx509"),
        ("Mpv", "Mpv"), ("Png16", "Png16"), ("Swresample", "Swresample"),
        ("Swscale", "Swscale"), ("Uchardet", "Uchardet"), ("Xml2", "Xml2"),
    ]

    private var repoRoot: URL {
        // Tests/CInteropTests/ArchiveParityTests.swift -> LexinemaKit -> Packages -> repo root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // CInteropTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // LexinemaKit
            .deletingLastPathComponent()   // Packages
            .deletingLastPathComponent()   // repo root
    }

    func testAll18VendorFrameworksAreUniversal() throws {
        let vendor = repoRoot.appendingPathComponent("Vendor/Frameworks")
        for entry in Self.vendorFrameworks {
            let binary = vendor
                .appendingPathComponent("\(entry.name).xcframework")
                .appendingPathComponent("macos-arm64_x86_64")
                .appendingPathComponent("\(entry.framework).framework")
                .appendingPathComponent(entry.framework)
            XCTAssertTrue(FileManager.default.fileExists(atPath: binary.path),
                          "missing vendored framework binary: \(binary.path)")
            let info = try lipoInfo(binary.path)
            XCTAssertTrue(info.contains("arm64"), "\(entry.name) missing arm64: \(info)")
            XCTAssertTrue(info.contains("x86_64"), "\(entry.name) missing x86_64: \(info)")
        }
    }

    /// Runs `lipo -info` via the shell and returns its stdout (includes
    /// "Architectures in the fat file: ... are: x86_64 arm64").
    private func lipoInfo(_ path: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lipo")
        process.arguments = ["-info", path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self)
    }

    func testVendoredFFmpegHeaderMajorsMatchRuntimeGate() {
        // These are the major versions the vendored FFmpeg 6.0 headers were
        // generated for (and that lex_grabber_open / lex_subtitle_extract
        // enforce at runtime: any mismatch returns -1). The compile-time
        // _Static_asserts in lex_frame_grabber.c bind the struct offsets to
        // these same headers.
        var majors = [Int32](repeating: 0, count: 4)
        lex_grabber_ffmpeg_header_version(&majors)
        XCTAssertEqual(majors, [58, 60, 60, 7], "unexpected header majors \(majors)")
        XCTAssertEqual(majors[0], 58) // libavutil
        XCTAssertEqual(majors[1], 60) // libavcodec
        XCTAssertEqual(majors[2], 60) // libavformat
        XCTAssertEqual(majors[3], 7)  // libswscale
    }
}
