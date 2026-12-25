import CLexinemaFrameGrabber
import Foundation

private struct SendableOpaquePointer: @unchecked Sendable {
    let raw: OpaquePointer
}

/// Thread-safe FFmpeg preview frame grabber backed by `CLexinemaFrameGrabber`
/// (port of `lib/playback/ffmpeg_preview_frame_grabber.dart`).
///
/// Runs all native `lex_grabber_*` operations serially on a dedicated background
/// `DispatchQueue` so the main thread is never blocked.
public final class FfmpegPreviewFrameGrabber: SeekPreviewSource, @unchecked Sendable {
    public let info: GrabberMediaInfo

    private let queue = DispatchQueue(label: "lexinema.playback.framegrabber")
    private let lock = NSLock()
    private var handle: OpaquePointer?
    private var disposed = false

    private init(handle: OpaquePointer, info: GrabberMediaInfo) {
        self.handle = handle
        self.info = info
    }

    deinit {
        dispose()
    }

    /// Creates a grabber and opens `path` (local path or HTTP(S) URL) on a background queue.
    public static func open(
        path: String,
        headers: [String: String] = [:],
        timeoutMs: Int = 5000
    ) async throws -> FfmpegPreviewFrameGrabber {
        let headerBlob = FrameGrabberBridge.formatHeaders(headers)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let handle = lex_grabber_create() else {
                    continuation.resume(throwing: PreviewOpenError(code: -6))
                    return
                }
                let rc: Int32 = path.withCString { pathPtr in
                    if let headerBlob {
                        return headerBlob.withCString { hdrPtr in
                            lex_grabber_open(handle, pathPtr, hdrPtr, Int32(timeoutMs))
                        }
                    }
                    return lex_grabber_open(handle, pathPtr, nil, Int32(timeoutMs))
                }
                guard rc == 0 else {
                    lex_grabber_destroy(handle)
                    continuation.resume(throwing: PreviewOpenError(code: rc))
                    return
                }
                let info = GrabberMediaInfo(
                    durationMs: lex_grabber_duration_ms(handle),
                    videoWidth: Int(lex_grabber_video_width(handle)),
                    videoHeight: Int(lex_grabber_video_height(handle))
                )
                continuation.resume(returning: FfmpegPreviewFrameGrabber(handle: handle, info: info))
            }
        }
    }

    /// Grabs the video frame closest to `timestampMs`, scaled to `targetWidth`.
    public func grab(
        timestampMs: Int,
        targetWidth: Int = 160,
        timeoutMs: Int = 5000
    ) async throws -> ExtractedFrame? {
        let currentHandle = lock.withLock { disposed ? nil : handle }
        guard let currentHandle else { return nil }
        let handleBox = SendableOpaquePointer(raw: currentHandle)

        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                let stillAlive = self.lock.withLock { !self.disposed && self.handle == handleBox.raw }
                guard stillAlive else {
                    continuation.resume(returning: nil)
                    return
                }

                let rc = lex_grabber_grab(handleBox.raw, Int64(timestampMs), Int32(targetWidth), Int32(timeoutMs))
                guard rc == 0 else {
                    if rc == FrameGrabberError.busyOrInterrupted.code {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(throwing: PreviewGrabError(code: rc))
                    }
                    return
                }

                let w = Int(lex_grabber_frame_width(handleBox.raw))
                let h = Int(lex_grabber_frame_height(handleBox.raw))
                guard w > 0, h > 0, let pixels = lex_grabber_frame_pixels(handleBox.raw) else {
                    continuation.resume(throwing: PreviewGrabError(code: FrameGrabberError.badFrame.code))
                    return
                }
                let byteCount = w * h * 4
                let data = Data(bytes: pixels, count: byteCount)
                continuation.resume(returning: ExtractedFrame(
                    timestampMs: timestampMs,
                    width: w,
                    height: h,
                    rgba: data
                ))
            }
        }
    }

    /// Signals cancellation of any in-flight native grab and destroys the handle once idle.
    public func dispose() {
        let h = lock.withLock { () -> OpaquePointer? in
            if disposed { return nil }
            disposed = true
            let current = handle
            handle = nil
            return current
        }
        guard let h else { return }
        let handleBox = SendableOpaquePointer(raw: h)
        // Interrupt immediately outside the serial queue so an in-flight grab unblocks promptly.
        _ = lex_grabber_interrupt(handleBox.raw)
        queue.async {
            lex_grabber_destroy(handleBox.raw)
        }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
