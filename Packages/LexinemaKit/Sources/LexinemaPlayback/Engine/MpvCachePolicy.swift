import Foundation
import LexinemaCore

/// Decides whether a media stream should route through the local playback cache
/// (port of `lib/playback/mpv_cache.dart`).
public struct MpvCachePolicy: Sendable, Equatable {
    public let mode: PlayerCacheMode
    public let learningMode: Bool

    public init(mode: PlayerCacheMode, learningMode: Bool) {
        self.mode = mode
        self.learningMode = learningMode
    }

    public init(cacheModeWire: String, learningMode: Bool) {
        self.mode = PlayerCacheMode.fromWire(cacheModeWire)
        self.learningMode = learningMode
    }

    /// Returns whether a remote stream should be served through the local block cache.
    public func shouldCache(isRemote: Bool) -> Bool {
        guard isRemote else { return false }
        switch mode {
        case .off:
            return false
        case .always:
            return true
        case .followLearning:
            return learningMode
        }
    }
}

/// Returns whether a playback target is eligible for single-file byte-range caching.
///
/// Local paths, local `/bridge/` relay URLs, and HLS `.m3u8` playlists are excluded.
public func isCacheableTarget(localPath: String? = nil, url: String? = nil) -> Bool {
    if localPath != nil { return false }
    guard let url, !url.isEmpty else { return false }
    guard url.hasPrefix("http://") || url.hasPrefix("https://") else { return false }
    let parsed = URL(string: url)
    let pathLower = (parsed?.path ?? url).lowercased()
    let hostLower = parsed?.host?.lowercased()
    if (hostLower == "127.0.0.1" || hostLower == "localhost") && pathLower.hasPrefix("/bridge/") {
        return false
    }
    if pathLower.hasSuffix(".m3u8") || pathLower.contains(".m3u8") {
        return false
    }
    return true
}

/// Exact contract log line for opening media.
public func openedThroughCacheLine(_ throughCache: Bool) -> String {
    "Opened media through the playback cache: \(throughCache)"
}

/// Exact contract warning message when configuring the playback cache fails.
public let playbackCacheConfigureFailedMessage = "Failed to configure the playback cache"
