import CoreGraphics
import Foundation

/// One preview thumbnail returned by `PlaybackPreview`.
public enum PreviewThumb: Sendable {
    case jpeg(timestampMs: Int, data: Data)
    case image(timestampMs: Int, image: CGImage)
    case loading

    public var timestampMs: Int {
        switch self {
        case .jpeg(let ts, _), .image(let ts, _): return ts
        case .loading: return 0
        }
    }
}

/// Two-tier hover seek preview controller with latest-wins single-flight deduplication
/// (port of `lib/playback/playback_preview.dart`).
///
/// Priority:
/// 1. BIF (trickplay) thumbnail bytes (zero decode cost).
/// 2. Native FFmpeg frame grabber fallback decoded to `CGImage`.
public actor PlaybackPreview {
    public let targetWidth: Int
    public let grabTimeoutMs: Int

    private var bif: BifFile?
    private var grabber: (any SeekPreviewSource)?
    private var grabberFactory: (@Sendable () async throws -> (any SeekPreviewSource)?)?
    private var grabberFailed = false
    private var grabberCreating: Task<(any SeekPreviewSource)?, Never>?
    private var seq = 0

    public init(targetWidth: Int = 160, grabTimeoutMs: Int = 5000) {
        self.targetWidth = targetWidth
        self.grabTimeoutMs = grabTimeoutMs
    }

    public func attach(
        bif: BifFile? = nil,
        grabberFactory: (@Sendable () async throws -> (any SeekPreviewSource)?)? = nil
    ) {
        seq += 1
        self.bif = bif
        self.grabberFactory = grabberFactory
        self.grabberFailed = false
        self.grabberCreating?.cancel()
        self.grabberCreating = nil
        self.grabber?.dispose()
        self.grabber = nil
    }

    public var hasSource: Bool {
        if let bif, !bif.entries.isEmpty { return true }
        return grabberFactory != nil || grabber != nil
    }

    /// Resolves the preview thumbnail at `positionMs`.
    /// Returns nil if superseded by a newer hover request or no source is available.
    public func frame(at positionMs: Int) async -> PreviewThumb? {
        if let bif, !bif.entries.isEmpty, let entry = bif.nearest(at: positionMs) {
            return .jpeg(timestampMs: entry.timestampMs, data: entry.jpeg)
        }

        seq += 1
        let mySeq = seq

        guard let activeGrabber = await ensureGrabber() else { return nil }
        guard mySeq == seq else { return nil }

        do {
            guard let frame = try await activeGrabber.grab(
                timestampMs: positionMs,
                targetWidth: targetWidth,
                timeoutMs: grabTimeoutMs
            ) else {
                return nil
            }
            guard mySeq == seq else { return nil }
            let image = try RawFrameDecoder.decodeRGBA(frame.rgba, width: frame.width, height: frame.height)
            guard mySeq == seq else { return nil }
            return .image(timestampMs: frame.timestampMs, image: image)
        } catch is PreviewGrabError {
            return nil
        } catch {
            if mySeq == seq {
                grabberFailed = true
            }
            return nil
        }
    }

    public func dispose() {
        seq += 1
        grabberCreating?.cancel()
        grabberCreating = nil
        grabber?.dispose()
        grabber = nil
        grabberFactory = nil
        bif = nil
    }

    private func ensureGrabber() async -> (any SeekPreviewSource)? {
        if let grabber { return grabber }
        if grabberFailed { return nil }
        guard let factory = grabberFactory else { return nil }
        if let existing = grabberCreating {
            return await existing.value
        }

        let task = Task<(any SeekPreviewSource)?, Never> {
            do {
                return try await factory()
            } catch {
                return nil
            }
        }
        grabberCreating = task
        let created = await task.value
        grabberCreating = nil
        if let created {
            grabber = created
        } else {
            grabberFailed = true
        }
        return created
    }
}
