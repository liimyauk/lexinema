import XCTest
import CUchardet

/// CUchardet: the vendored `Uchardet.xcframework` must load through the
/// package's `@rpath` settings and correctly identify UTF-8 and GBK samples.
final class CUchardetTests: XCTestCase {
    /// Detects the charset name of `data` with the same call sequence the old
    /// Flutter `MainFlutterWindow.detectCharset` used.
    private func detect(_ data: Data) -> String {
        guard let detector = uchardet_new() else { return "" }
        defer { uchardet_delete(detector) }
        let rc: Int32 = data.withUnsafeBytes { raw in
            uchardet_handle_data(detector, raw.bindMemory(to: CChar.self).baseAddress, UInt32(data.count))
        }
        XCTAssertEqual(rc, 0, "uchardet_handle_data failed with \(rc)")
        uchardet_data_end(detector)
        guard let name = uchardet_get_charset(detector) else { return "" }
        return String(cString: name)
    }

    func testDetectsUTF8() {
        let text = "The quick brown fox jumps over the lazy dog. Hello world, this is a UTF-8 sample. 你好世界，这是 UTF-8 文本。"
        let name = detect(Data(text.utf8))
        XCTAssertEqual(name.uppercased(), "UTF-8")
    }

    func testDetectsGBK() {
        // "你好世界，这是简体中文测试。" encoded in GBK (GB18030 is a superset).
        let gbkBytes: [UInt8] = [
            0xC4, 0xE3, 0xBA, 0xC3, 0xCA, 0xC0, 0xBD, 0xE7, 0xA3, 0xAC, 0xD5, 0xE2, 0xCA, 0xC7,
            0xBC, 0xF2, 0xCC, 0xE5, 0xD6, 0xD0, 0xCE, 0xC4, 0xB2, 0xE2, 0xCA, 0xD4, 0xA1, 0xA3,
        ]
        let name = detect(Data(gbkBytes))
        // uchardet reports the GB family as GB18030 for GBK input.
        XCTAssertTrue(name == "GB18030" || name == "GBK" || name == "GB2312",
                      "expected a GB encoding, got '\(name)'")
    }

    func testEmptyInputIsHandled() {
        XCTAssertEqual(detect(Data()), "")
    }
}
