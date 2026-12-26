import CLexinemaFrameGrabber
import Foundation

private struct SendableOpaquePointer: @unchecked Sendable {
    let raw: OpaquePointer
}

/// Thread-safe FFmpeg preview frame grabber backed by `CLexinemaFrameGrabber`
/// (port of `lib/playback/ffmpeg_preview_frame_grabber.dart`).
///
/// Uses a single-slot latest-wins scheduler (at most 1 executing + 1 pending latest timestamp)
/// on a dedicated background `DispatchQueue` so scrubbing rapidly never builds a decode backlog.
public final class FfmpegPreviewFrameGrabber: SeekPreviewSource, @unchecked Sendable {
    public let info: GrabberMediaInfo

    private struct PendingRequest {
        let timestampMs: Int
        let targetWidth: Int
        let timeoutMs: Int
        let continuation: CheckedContinuation<ExtractedFrame?, Error>
    }

    private let queue = DispatchQueue(label: "lexinema.playback.framegrabber")
    private let lock = NSLock()
    private var handle: OpaquePointer?
    private var disposed = false
    private var running = false
    private var pending: PendingRequest?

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
    /// When a grab is already running, only the newest pending request is retained;
    /// any previously queued request is resumed with `nil`.
    public func grab(
        timestampMs: Int,
        targetWidth: Int = 160,
        timeoutMs: Int = 5000
    ) async throws -> ExtractedFrame? {
        try await withCheckedThrowingContinuation { continuation in
            let req = PendingRequest(
                timestampMs: timestampMs,
                targetWidth: targetWidth,
                timeoutMs: timeoutMs,
                continuation: continuation
            )

            var superseded: PendingRequest?
            var shouldStart = false
            var isDisposed = false
            lock.withLock {
                if disposed || handle == nil {
                    isDisposed = true
                    return
                }
                if running {
                    superseded = pending
                    pending = req
                } else {
                    running = true
                    pending = req
                    shouldStart = true
                }
            }

            if isDisposed {
                continuation.resume(returning: nil)
                return
            }
            superseded?.continuation.resume(returning: nil)
            if shouldStart {
                scheduleDrain()
            }
        }
    }

    private func scheduleDrain() {
        queue.async { [weak self] in
            guard let self else { return }
            while true {
                let (req, currentHandle) = self.lock.withLock { () -> (PendingRequest?, OpaquePointer?) in
                    if self.disposed || self.handle == nil {
                        let dropped = self.pending
                        self.pending = nil
                        self.running = false
                        return (dropped, nil)
                    }
                    guard let next = self.pending else {
                        self.running = false
                        return (nil, nil)
                    }
                    self.pending = nil
                    return (next, self.handle)
                }

                guard let req else { return }
                guard let currentHandle else {
                    req.continuation.resume(returning: nil)
                    return
                }

                let rc = lex_grabber_grab(
                    currentHandle,
                    Int64(req.timestampMs),
                    Int32(req.targetWidth),
                    Int32(req.timeoutMs)
                )
                guard rc == 0 else {
                    if rc == FrameGrabberError.busyOrInterrupted.code {
                        req.continuation.resume(returning: nil)
                    } else {
                        req.continuation.resume(throwing: PreviewGrabError(code: rc))
                    }
                    continue
                }

                let w = Int(lex_grabber_frame_width(currentHandle))
                let h = Int(lex_grabber_frame_height(currentHandle))
                guard w > 0, h > 0, let pixels = lex_grabber_frame_pixels(currentHandle) else {
                    req.continuation.resume(throwing: PreviewGrabError(code: FrameGrabberError.badFrame.code))
                    continue
                }
                let byteCount = w * h * 4
                let data = Data(bytes: pixels, count: byteCount)
                req.continuation.resume(returning: ExtractedFrame(
                    timestampMs: req.timestampMs,
                    width: w,
                    height: h,
                    rgba: data
                ))
            }
        }
    }

    /// Signals cancellation of any in-flight native grab, drops any waiting request, and destroys the handle once idle.
    public func dispose() {
        let (h, dropped) = lock.withLock { () -> (OpaquePointer?, PendingRequest?) in
            if disposed { return (nil, nil) }
            disposed = true
            let current = handle
            handle = nil
            let p = pending
            pending = nil
            return (current, p)
        }
        dropped?.continuation.resume(returning: nil)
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
