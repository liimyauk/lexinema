import Foundation
import LexinemaCore
import LexinemaDatabase

/// Resolved playback target for video size probing.
public struct SizeProbeTarget: Sendable {
    public let url: String
    public let release: (@Sendable () async throws -> Void)?

    public init(url: String, release: (@Sendable () async throws -> Void)? = nil) {
        self.url = url
        self.release = release
    }
}

/// Resolves `(sourceId, remoteKey)` into a probeable path or URL.
public typealias SizeProbeResolver = @Sendable (_ sourceId: Int, _ remoteKey: String) async throws -> SizeProbeTarget?

/// Batch backfill service populating missing `width`/`height` in `media_versions`
/// (port of `lib/services/video_size_backfill.dart`).
public final class VideoSizeBackfill: Sendable {
    public let media: MediaRepository
    public let probe: any VideoSizeProbe
    public let resolve: SizeProbeResolver

    public init(
        media: MediaRepository,
        probe: any VideoSizeProbe = FfmpegVideoSizeProbe(),
        resolve: @escaping SizeProbeResolver
    ) {
        self.media = media
        self.probe = probe
        self.resolve = resolve
    }

    /// Backfills up to `limit` versions missing dimensions; returns count updated.
    @discardableResult
    public func runOnce(limit: Int = 20) async -> Int {
        var filled = 0
        for version in media.versionsMissingVideoSize(limit: limit) {
            guard let id = version.id else { continue }
            let target: SizeProbeTarget?
            do {
                target = try await resolve(version.sourceId, version.remoteKey)
            } catch {
                target = nil
            }
            guard let target else {
                AppLog.w("lexinema.scrape", "Failed to resolve playback for the size probe sourceId=\(version.sourceId)")
                continue
            }

            let size = await probe.probe(pathOrURL: target.url)
            if let release = target.release {
                do {
                    try await release()
                } catch {
                    AppLog.w("lexinema.scrape", "Failed to release the size probe source")
                }
            }
            guard let size else {
                continue
            }
            media.setVersionSize(id, width: size.width, height: size.height)
            filled += 1
        }
        return filled
    }
}
