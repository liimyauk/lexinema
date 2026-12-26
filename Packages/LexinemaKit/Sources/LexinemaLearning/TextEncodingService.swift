import CoreFoundation
import CUchardet
import Foundation

/// Native character-encoding detection and decoding backed directly by `CUchardet`
/// and CoreFoundation IANA charset conversion (replaces Flutter `TextEncodingChannel`).
public enum TextEncodingService {
    /// Maximum prefix fed to UTF-8 fast validation and `uchardet` (avoids scanning
    /// tens of megabytes of danmaku XML or subtitle blobs end-to-end).
    public static let maxSampleBytes = 65_536

    /// Detects the IANA charset name for `data` using a fast UTF-8 short-circuit followed
    /// by `uchardet` over at most the first `65_536` bytes; returns `nil` if unknown.
    public static func detect(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        if hasUTF8BOM(data) {
            return "UTF-8"
        }
        let sampleLength = min(data.count, maxSampleBytes)
        let isTruncatedSample = data.count > maxSampleBytes
        let isValidUTF8 = data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            return isValidUTF8Prefix(
                base,
                count: sampleLength,
                allowTruncatedTail: isTruncatedSample
            )
        }
        if isValidUTF8 {
            return "UTF-8"
        }

        guard let handle = uchardet_new() else { return nil }
        defer { uchardet_delete(handle) }

        let rc: Int32 = data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else {
                return -1
            }
            return uchardet_handle_data(handle, base, UInt32(sampleLength))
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

    /// Strict RFC 3629 UTF-8 validation over the first `count` bytes.
    /// Rejects `0x00` (common in BOM-less UTF-16/UTF-32 ASCII text) and `0x1B`
    /// (ISO-2022 escape sequences) so those fall through to `uchardet`.
    private static func isValidUTF8Prefix(
        _ bytes: UnsafePointer<UInt8>,
        count: Int,
        allowTruncatedTail: Bool
    ) -> Bool {
        var i = 0
        while i < count {
            let b0 = bytes[i]
            if b0 == 0x00 || b0 == 0x1B {
                return false
            }
            if b0 < 0x80 {
                i += 1
                continue
            }
            let seqLen: Int
            let minB1: UInt8
            let maxB1: UInt8
            if b0 >= 0xC2 && b0 <= 0xDF {
                seqLen = 2
                minB1 = 0x80
                maxB1 = 0xBF
            } else if b0 == 0xE0 {
                seqLen = 3
                minB1 = 0xA0
                maxB1 = 0xBF
            } else if (b0 >= 0xE1 && b0 <= 0xEC) || b0 == 0xEE || b0 == 0xEF {
                seqLen = 3
                minB1 = 0x80
                maxB1 = 0xBF
            } else if b0 == 0xED {
                seqLen = 3
                minB1 = 0x80
                maxB1 = 0x9F
            } else if b0 == 0xF0 {
                seqLen = 4
                minB1 = 0x90
                maxB1 = 0xBF
            } else if b0 >= 0xF1 && b0 <= 0xF3 {
                seqLen = 4
                minB1 = 0x80
                maxB1 = 0xBF
            } else if b0 == 0xF4 {
                seqLen = 4
                minB1 = 0x80
                maxB1 = 0x8F
            } else {
                return false
            }

            if i + seqLen > count {
                guard allowTruncatedTail else { return false }
                if i + 1 < count {
                    let b1 = bytes[i + 1]
                    guard b1 >= minB1 && b1 <= maxB1 else { return false }
                }
                if i + 2 < count {
                    let b2 = bytes[i + 2]
                    guard b2 >= 0x80 && b2 <= 0xBF else { return false }
                }
                return true
            }

            let b1 = bytes[i + 1]
            guard b1 >= minB1 && b1 <= maxB1 else { return false }
            if seqLen >= 3 {
                let b2 = bytes[i + 2]
                guard b2 >= 0x80 && b2 <= 0xBF else { return false }
            }
            if seqLen == 4 {
                let b3 = bytes[i + 3]
                guard b3 >= 0x80 && b3 <= 0xBF else { return false }
            }
            i += seqLen
        }
        return true
    }
}
