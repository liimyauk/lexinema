import CLexinemaFrameGrabber
import Foundation

/// Swift bridge over `CLexinemaFrameGrabber`'s C API (`lex_grabber_*`, `lex_subtitle_extract`).
public enum FrameGrabberBridge {
    /// Returns the vendored FFmpeg library major versions `[avutil, avcodec, avformat, swscale]`.
    public static func ffmpegHeaderVersions() -> [Int32] {
        var versions = [Int32](repeating: 0, count: 4)
        versions.withUnsafeMutableBufferPointer { buf in
            lex_grabber_ffmpeg_header_version(buf.baseAddress)
        }
        return versions
    }

    /// Formats an HTTP header map into FFmpeg's `"Key: Value\r\n..."` option blob.
    public static func formatHeaders(_ headers: [String: String]) -> String? {
        guard !headers.isEmpty else { return nil }
        return headers
            .sorted(by: { $0.key.lowercased() < $1.key.lowercased() })
            .map { "\($0.key): \($0.value)\r\n" }
            .joined()
    }

    /// Extracts an embedded text subtitle track into an ASS document string.
    public static func extractSubtitleASS(
        path: String,
        headers: [String: String] = [:],
        trackIndex: Int,
        timeoutMs: Int = 5000
    ) throws -> String {
        var errCode: Int32 = 0
        let headerBlob = formatHeaders(headers)
        let cStr: UnsafeMutablePointer<CChar>? = path.withCString { pathPtr in
            if let headerBlob {
                return headerBlob.withCString { hdrPtr in
                    lex_subtitle_extract(pathPtr, hdrPtr, Int32(trackIndex), Int32(timeoutMs), &errCode)
                }
            }
            return lex_subtitle_extract(pathPtr, nil, Int32(trackIndex), Int32(timeoutMs), &errCode)
        }
        guard let cStr else {
            throw FrameGrabberError(code: errCode)
        }
        defer { lex_subtitle_free(cStr) }
        return String(cString: cStr)
    }
}
