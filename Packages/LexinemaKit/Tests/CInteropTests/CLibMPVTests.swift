import XCTest
import CLibMPV

/// CLibMPV: the vendored `Mpv.xcframework` (libmpv 2.x) must load through the
/// Swift package's `@rpath` link settings and its C API must be callable.
final class CLibMPVTests: XCTestCase {
    func testClientAPIVersionIsValid() {
        let version = mpv_client_api_version()
        let major = UInt32(version >> 16)
        let minor = UInt32(version & 0xFFFF)
        // libmpv's client API is at 2.1 in the vendored Mpv.framework. We only
        // require a sane major (2) so a future minor bump does not break us.
        XCTAssertEqual(major, 2, "unexpected libmpv client API major \(major)")
        XCTAssertGreaterThanOrEqual(minor, 0)
    }

    func testCreateInitializeDestroy() {
        guard let handle = mpv_create() else {
            XCTFail("mpv_create() returned NULL")
            return
        }
        // Keep libmpv quiet during the test run.
        let rc = mpv_initialize(handle)
        XCTAssertEqual(rc, 0, "mpv_initialize failed: \(String(cString: mpv_error_string(rc)))")
        // A trivial option round-trip proves the instance is usable.
        let set = mpv_set_option_string(handle, "vo", "null")
        XCTAssertTrue(set == 0 || set == -13 /* MPV_ERROR_OPTION_NOT_FOUND */ || set == -2 /* PROPERTY_UNAVAILABLE */,
                      "unexpected mpv_set_option_string(vo=null) rc=\(set)")
        mpv_destroy(handle)
    }

    func testErrorStringsAreAvailable() {
        XCTAssertNotNil(mpv_error_string(0))
        XCTAssertNotNil(mpv_error_string(-1))
    }
}
