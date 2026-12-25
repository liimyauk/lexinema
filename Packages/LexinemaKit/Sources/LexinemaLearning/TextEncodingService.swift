import CoreFoundation
import CUchardet
import Foundation

/// Native character-encoding detection and decoding backed directly by `CUchardet`
/// and CoreFoundation IANA charset conversion (replaces Flutter `TextEncodingChannel`).
public enum TextEncodingService {
    /// Detects the IANA charset name for `data` using `uchardet`; returns `nil` if unknown.
    public static func detect(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        if hasUTF8BOM(data) {
            return "UTF-8"
        }
        guard let handle = uchardet_new() else { return nil }
        defer { uchardet_delete(handle) }

        let rc: Int32 = data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else {
                return -1
            }
            return uchardet_handle_data(handle, base, UInt32(raw.count))
        }
        guard rc == 0 else { return nil }
        uchardet_data_end(handle)
        guard let cName = uchardet_get_charset(handle) else { return nil }
        let name = String(cString: cName).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// Decodes `data` using an IANA charset name via `CFStringConvertIANACharSetNameToEncoding`.
    /// Returns `nil` when the charset is unsupported or decoding fails.
    public static func decode(_ data: Data, charset: String) -> String? {
        if hasUTF8BOM(data) {
            return String(data: data.dropFirst(3), encoding: .utf8)
        }
        let trimmed = charset.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.caseInsensitiveCompare("UTF-8") == .orderedSame {
            return String(data: data, encoding: .utf8)
        }
        let cfEncoding = CFStringConvertIANACharSetNameToEncoding(trimmed as CFString)
        guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        let encoding = String.Encoding(rawValue: nsEncoding)
        return String(data: data, encoding: encoding)
    }

    /// Detects encoding and decodes `data`, falling back to lossy UTF-8 decoding
    /// (invalid bytes become U+FFFD, never throws).
    public static func decodeText(_ data: Data) -> String {
        if hasUTF8BOM(data) {
            return String(decoding: data.dropFirst(3), as: UTF8.self)
        }
        if let charset = detect(data),
           charset.caseInsensitiveCompare("UTF-8") != .orderedSame,
           let decoded = decode(data, charset: charset) {
            return decoded
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Reads a text file (e.g. external subtitle) at `path` with encoding sniffing.
    public static func readTextFile(at path: String) throws -> String {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return decodeText(data)
    }

    private static func hasUTF8BOM(_ data: Data) -> Bool {
        data.count >= 3
            && data[data.startIndex] == 0xEF
            && data[data.index(data.startIndex, offsetBy: 1)] == 0xBB
            && data[data.index(data.startIndex, offsetBy: 2)] == 0xBF
    }
}
