import CLexinemaFrameGrabber
import Foundation

/// Detected video dimensions and optional duration in milliseconds.
public struct VideoSize: Sendable, Equatable, Hashable {
    public let width: Int
    public let height: Int
    public let durationMs: Int?

    public init(width: Int, height: Int, durationMs: Int? = nil) {
        self.width = width
        self.height = height
        self.durationMs = durationMs
    }
}

/// Abstract video size probe (injectable for offline tests).
public protocol VideoSizeProbe: Sendable {
    /// Returns `nil` on any open/read failure (never throws).
    func probe(pathOrURL: String, headers: [String: String]) async -> VideoSize?
}

public extension VideoSizeProbe {
    func probe(pathOrURL: String) async -> VideoSize? {
        await probe(pathOrURL: pathOrURL, headers: [:])
    }
}

/// Native `CLexinemaFrameGrabber` video size probe (port of `lib/services/video_size_probe.dart`).
///
/// Opens the media header on a detached task, reads width/height/duration, and immediately
/// destroys the handle without decoding any video frames.
public final class FfmpegVideoSizeProbe: VideoSizeProbe, Sendable {
    public let timeoutMs: Int

    public init(timeoutMs: Int = 10_000) {
        self.timeoutMs = timeoutMs
    }

    public func probe(pathOrURL: String, headers: [String: String] = [:]) async -> VideoSize? {
        let headerBlob = headers.isEmpty
            ? nil
            : headers
                .sorted(by: { $0.key.lowercased() < $1.key.lowercased() })
                .map { "\($0.key): \($0.value)\r\n" }
                .joined()
        let timeout = self.timeoutMs

        return await Task.detached(priority: .utility) {
            Self.probeSync(pathOrURL: pathOrURL, headers: headerBlob, timeoutMs: timeout)
        }.value
    }

    private static func probeSync(pathOrURL: String, headers: String?, timeoutMs: Int) -> VideoSize? {
        guard let handle = lex_grabber_create() else { return nil }
        defer { lex_grabber_destroy(handle) }

        let rc: Int32 = pathOrURL.withCString { pathPtr in
            if let headers {
                return headers.withCString { hdrPtr in
                    lex_grabber_open(handle, pathPtr, hdrPtr, Int32(timeoutMs))
                }
            }
            return lex_grabber_open(handle, pathPtr, nil, Int32(timeoutMs))
        }
        guard rc == 0 else { return nil }

        let width = Int(lex_grabber_video_width(handle))
        let height = Int(lex_grabber_video_height(handle))
        guard width > 0, height > 0 else { return nil }

        let duration = Int(lex_grabber_duration_ms(handle))
        return VideoSize(width: width, height: height, durationMs: duration > 0 ? duration : nil)
    }
}
