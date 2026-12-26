import Foundation

public enum LexinemaHTTP {
    /// Unified User-Agent across Emby/Jellyfin API, MediaCacheServer, libmpv and FFmpeg grabber.
    /// Matches MpvConfiguration.defaultUserAgent contract ("Lexinema/1.0.0").
    public static let defaultUserAgent = "Lexinema/1.0.0"

    /// Resolves custom User-Agent override from a source's `extra["customUserAgent"]`,
    /// falling back to `defaultUserAgent`.
    public static func userAgent(for extra: [String: String]) -> String {
        let raw = extra["customUserAgent"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? defaultUserAgent : raw
    }
}
