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

/// Two-tier hover seek preview controller with single-slot latest-wins scheduling
/// and a lightweight bucketed `CGImage` LRU cache (port of `lib/playback/playback_preview.dart`).
///
/// Priority:
/// 1. BIF (trickplay) thumbnail bytes (zero decode cost).
/// 2. Bucketed `CGImage` LRU cache (1s buckets, max 64 frames).
/// 3. Native FFmpeg frame grabber fallback (at most 1 executing + 1 pending latest timestamp).
public actor PlaybackPreview {
    public static let defaultCacheCapacity = 64
    public static let defaultBucketMs = 1000

    public let targetWidth: Int
    public let grabTimeoutMs: Int
    private let cacheCapacity: Int
    private let bucketMs: Int

    private var bif: BifFile?
    private var grabber: (any SeekPreviewSource)?
    private var grabberFactory: (@Sendable () async throws -> (any SeekPreviewSource)?)?
    private var grabberFailed = false
    private var grabberCreating: Task<(any SeekPreviewSource)?, Never>?
    private var seq = 0

    // Single-slot latest-wins grab scheduler.
    private var inFlightGrab = false
    private var pendingRequest: (positionMs: Int, seq: Int, continuation: CheckedContinuation<PreviewThumb?, Never>)?

    // Lightweight LRU CGImage cache keyed by quantized timestamp bucket.
    private var imageCache: [Int: (timestampMs: Int, image: CGImage)] = [:]
    private var lruOrder: [Int] = []

    public init(
        targetWidth: Int = 160,
        grabTimeoutMs: Int = 5000,
        cacheCapacity: Int = defaultCacheCapacity,
        bucketMs: Int = defaultBucketMs
    ) {
        self.targetWidth = targetWidth
        self.grabTimeoutMs = grabTimeoutMs
        self.cacheCapacity = max(0, cacheCapacity)
        self.bucketMs = max(1, bucketMs)
    }

    public func attach(
        bif: BifFile? = nil,
        grabberFactory: (@Sendable () async throws -> (any SeekPreviewSource)?)? = nil
    ) {
        seq += 1
        let dropped = pendingRequest
        pendingRequest = nil
        dropped?.continuation.resume(returning: nil)

        self.bif = bif
        self.grabberFactory = grabberFactory
        self.grabberFailed = false
        self.grabberCreating?.cancel()
        self.grabberCreating = nil
        self.grabber?.dispose()
        self.grabber = nil
        clearCache()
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

        let bucket = bucketKey(for: positionMs)
        if let cached = cachedImage(for: bucket) {
            return .image(timestampMs: cached.timestampMs, image: cached.image)
        }

        seq += 1
        let mySeq = seq

        if inFlightGrab {
            return await withCheckedContinuation { continuation in
                let superseded = pendingRequest
                pendingRequest = (positionMs: positionMs, seq: mySeq, continuation: continuation)
                superseded?.continuation.resume(returning: nil)
            }
        }

        inFlightGrab = true
        let result = await performGrab(positionMs: positionMs, requestSeq: mySeq)
        drainPending()
        return result
    }

    public func dispose() {
        seq += 1
        let dropped = pendingRequest
        pendingRequest = nil
        dropped?.continuation.resume(returning: nil)

        grabberCreating?.cancel()
        grabberCreating = nil
        grabber?.dispose()
        grabber = nil
        grabberFactory = nil
        bif = nil
        clearCache()
    }

    private func drainPending() {
        guard let next = pendingRequest else {
            inFlightGrab = false
            return
        }
        pendingRequest = nil
        Task {
            let result = await self.performGrab(positionMs: next.positionMs, requestSeq: next.seq)
            next.continuation.resume(returning: result)
            self.drainPending()
        }
    }

    private func performGrab(positionMs: Int, requestSeq: Int) async -> PreviewThumb? {
        guard requestSeq == seq else { return nil }
        let bucket = bucketKey(for: positionMs)
        if let cached = cachedImage(for: bucket) {
            return .image(timestampMs: cached.timestampMs, image: cached.image)
        }

        guard let activeGrabber = await ensureGrabber() else { return nil }
        guard requestSeq == seq else { return nil }

        do {
            guard let frame = try await activeGrabber.grab(
                timestampMs: positionMs,
                targetWidth: targetWidth,
                timeoutMs: grabTimeoutMs
            ) else {
                return nil
            }
            guard requestSeq == seq else { return nil }
            let image = try RawFrameDecoder.decodeRGBA(frame.rgba, width: frame.width, height: frame.height)
            guard requestSeq == seq else { return nil }
            storeCache(bucket: bucket, timestampMs: frame.timestampMs, image: image)
            return .image(timestampMs: frame.timestampMs, image: image)
        } catch is PreviewGrabError {
            return nil
        } catch {
            if requestSeq == seq {
                grabberFailed = true
            }
            return nil
        }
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

    // MARK: - Bucketed LRU Cache

    private func bucketKey(for positionMs: Int) -> Int {
        max(0, positionMs) / bucketMs
    }

    private func cachedImage(for bucket: Int) -> (timestampMs: Int, image: CGImage)? {
        guard cacheCapacity > 0, let entry = imageCache[bucket] else { return nil }
        if let idx = lruOrder.firstIndex(of: bucket) {
            lruOrder.remove(at: idx)
            lruOrder.append(bucket)
        }
        return entry
    }

    private func storeCache(bucket: Int, timestampMs: Int, image: CGImage) {
        guard cacheCapacity > 0 else { return }
        imageCache[bucket] = (timestampMs: timestampMs, image: image)
        if let idx = lruOrder.firstIndex(of: bucket) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(bucket)
        while lruOrder.count > cacheCapacity {
            let evicted = lruOrder.removeFirst()
            imageCache.removeValue(forKey: evicted)
        }
    }

    private func clearCache() {
        imageCache.removeAll()
        lruOrder.removeAll()
    }
}
