import Foundation

/// Metadata fallback entry derived solely from a parsed filename
/// (port of `lib/scraper/file_fallback_scraper.dart`).
public struct FileFallbackEntry: Sendable, Equatable {
    /// `"movie"` or `"episode"`.
    public let kind: String
    public let title: String
    public let year: Int?
    public let seasonNumber: Int?
    public let episodeNumber: Int?

    public init(
        kind: String,
        title: String,
        year: Int? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil
    ) {
        self.kind = kind
        self.title = title
        self.year = year
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
    }
}

/// Builds a fallback entry when TMDB is unconfigured or misses.
public func fileFallback(for name: ParsedMediaName) -> FileFallbackEntry {
    if name.isEpisode, let episode = name.episode {
        let season = name.season ?? 1
        let s = String(format: "%02d", season)
        let e = String(format: "%02d", episode)
        return FileFallbackEntry(
            kind: "episode",
            title: "\(name.title) S\(s)E\(e)",
            year: name.year,
            seasonNumber: name.season,
            episodeNumber: episode
        )
    }
    return FileFallbackEntry(kind: "movie", title: name.title, year: name.year)
}

/// Fallback `people_json` is always an empty JSON array.
public func fallbackPeopleJSON() -> String {
    "[]"
}
