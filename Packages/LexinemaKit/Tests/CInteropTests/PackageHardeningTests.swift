import XCTest

/// Build-integration guards for the LexinemaKit package.
final class PackageHardeningTests: XCTestCase {
    /// The package manifest must keep declaring the Swift 6 tools version and
    /// the macOS 14 floor; and the C interop modules must stay package targets
    /// (their linkage is the vendored XCFrameworks, not compiled C sources).
    func testPackageManifestDeclaresPhase0Constraints() throws {
        let packageDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // CInteropTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // LexinemaKit
        let manifest = try String(contentsOf: packageDir.appendingPathComponent("Package.swift"), encoding: .utf8)
        XCTAssertTrue(manifest.contains("// swift-tools-version: 6.0"))
        XCTAssertTrue(manifest.contains(".macOS(.v14)"))
        XCTAssertTrue(manifest.contains("name: \"CLibMPV\""))
        XCTAssertTrue(manifest.contains("name: \"CUchardet\""))
        XCTAssertTrue(manifest.contains("name: \"CLexinemaFrameGrabber\""))
    }
}
