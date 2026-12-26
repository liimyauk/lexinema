import Foundation
import LexinemaCore
import LexinemaDatabase

/// One file target entering the scrape pipeline (from `scrape_queue` + file fingerprint).
public struct ScrapeTarget: Sendable, Equatable {
    public let sourceId: Int
    public let remoteKey: String
    public let container: String?
    public let fileSize: Int?
    public let fileModifiedAt: String?
    public let fileEtag: String?

    public init(
        sourceId: Int,
        remoteKey: String,
        container: String? = nil,
        fileSize: Int? = nil,
        fileModifiedAt: String? = nil,
        fileEtag: String? = nil
    ) {
        self.sourceId = sourceId
        self.remoteKey = remoteKey
        self.container = container
        self.fileSize = fileSize
        self.fileModifiedAt = fileModifiedAt
        self.fileEtag = fileEtag
    }
}

/// Combined series + episode detail returned by `MediaScraper.scrapeEpisode`.
public struct ScrapedEpisode: Sendable, Equatable {
    public let series: TmdbDetail
    public let episode: TmdbEpisodeDetail

    public init(series: TmdbDetail, episode: TmdbEpisodeDetail) {
        self.series = series
        self.episode = episode
    }
}

/// Abstract metadata scraper source (`nil` return = miss / fallback).
public protocol MediaScraper: Sendable {
    func scrapeMovie(_ name: ParsedMediaName) async -> TmdbDetail?
    func scrapeEpisode(_ name: ParsedMediaName) async -> ScrapedEpisode?
}

/// TMDB-backed `MediaScraper`: search -> detail -> episode detail.
/// Treats network/parse errors as misses so offline scans fall back cleanly.
public final class TmdbMediaScraper: MediaScraper, Sendable {
    public let gateway: any TmdbGateway

    public init(gateway: any TmdbGateway) {
        self.gateway = gateway
    }

    public func scrapeMovie(_ name: ParsedMediaName) async -> TmdbDetail? {
        do {
            guard let hit = try await gateway.searchMovie(query: name.title, year: name.year) else {
                return nil
            }
            return try await gateway.movieDetail(tmdbId: hit.tmdbId)
        } catch {
            return nil
        }
    }

    public func scrapeEpisode(_ name: ParsedMediaName) async -> ScrapedEpisode? {
        guard let episodeNumber = name.episode else { return nil }
        do {
            guard let series = try await gateway.searchTv(query: name.title, year: name.year) else {
                return nil
            }
            let detail = try await gateway.tvDetail(tmdbId: series.tmdbId)
            guard let episode = try await gateway.episodeDetail(
                tmdbId: detail.tmdbId,
                season: name.season ?? 1,
                episode: episodeNumber
            ) else {
                return nil
            }
            return ScrapedEpisode(series: detail, episode: episode)
        } catch {
            return nil
        }
    }
}

/// Full scrape pipeline: naming parse -> TMDB (or filename fallback) -> poster persistence
/// -> `media_entries` / `media_versions` database upsert
/// (port of `lib/scraper/scraper_pipeline.dart`).
public final class ScraperPipeline: Sendable {
    public let media: MediaRepository
    public let posters: PosterStore
    public let scraper: (any MediaScraper)?

    public init(
        media: MediaRepository,
        posters: PosterStore,
        scraper: (any MediaScraper)? = nil
    ) {
        self.media = media
        self.posters = posters
        self.scraper = scraper
    }

    public func process(_ target: ScrapeTarget) async throws -> ScrapeOutcome {
        let parsed = parseMediaPath(target.remoteKey)
        if parsed.isEpisode {
            return await scrapeEpisode(target, parsed: parsed)
        }
        return await scrapeMovie(target, parsed: parsed)
    }

    // MARK: - Movie

    private func scrapeMovie(_ target: ScrapeTarget, parsed: ParsedMediaName) async -> ScrapeOutcome {
        guard let match = await scraper?.scrapeMovie(parsed) else {
            upsertFallback(target: target, fallback: fileFallback(for: parsed))
            return .fallback
        }

        let tmdbKey = match.tmdbId
        let existingEntry = media.entryByTmdb(tmdbKey)
        let posterRef: String?
        if let existing = existingEntry?.posterRef {
            posterRef = existing
        } else {
            posterRef = await savePoster(match.posterPath)
        }
        let backdropRef: String?
        if let existing = existingEntry?.backdropRef {
            backdropRef = existing
        } else {
            backdropRef = await savePoster(match.backdropPath)
        }
        let peopleJSON = Self.peopleJSON(match.people)
        let runtimeMs = match.runtimeMinutes.map { $0 * 60_000 }

        try? media.db.transaction {
            let entryId: Int
            if let existing = existingEntry, let id = existing.id {
                media.updateEntryMetadata(
                    id,
                    title: match.title.isEmpty ? nil : match.title,
                    year: match.year,
                    communityRating: match.rating,
                    overview: match.overview,
                    posterRef: posterRef ?? existing.posterRef,
                    backdropRef: backdropRef,
                    peopleJson: peopleJSON,
                    runtimeMs: runtimeMs
                )
                entryId = id
            } else {
                entryId = media.insertEntry(EntryRow(
                    kind: "movie",
                    tmdbId: tmdbKey,
                    imdbId: match.imdbId,
                    title: match.title,
                    year: match.year,
                    communityRating: match.rating,
                    overview: match.overview,
                    posterRef: posterRef,
                    backdropRef: backdropRef,
                    peopleJson: peopleJSON,
                    runtimeMs: runtimeMs
                ))
            }
            upsertVersion(target: target, entryId: entryId)
        }
        return .matched
    }

    // MARK: - Episode (Series -> Season -> Episode hierarchy)

    private func scrapeEpisode(_ target: ScrapeTarget, parsed: ParsedMediaName) async -> ScrapeOutcome {
        guard let match = await scraper?.scrapeEpisode(parsed), let episodeNumber = parsed.episode else {
            upsertFallback(target: target, fallback: fileFallback(for: parsed))
            return .fallback
        }

        let seriesKey = "tv.\(match.series.tmdbId)"
        let seasonNumber = parsed.season ?? 1

        // Perform all lookups and image downloads BEFORE opening the write transaction.
        let existingSeries = media.entryByTmdb(seriesKey)
        let existingSeason = existingSeries?.id.flatMap { findSeasonEntry(seriesId: $0, season: seasonNumber) }
        let existingEpisode = existingSeason?.id.flatMap { findEpisodeEntry(seasonId: $0, episodeNumber: episodeNumber) }

        let seriesPosterRef: String?
        if let existing = existingSeries?.posterRef {
            seriesPosterRef = existing
        } else if existingSeries == nil {
            seriesPosterRef = await savePoster(match.series.posterPath)
        } else {
            seriesPosterRef = nil
        }

        let seriesBackdropRef: String?
        if let existing = existingSeries?.backdropRef {
            seriesBackdropRef = existing
        } else {
            seriesBackdropRef = await savePoster(match.series.backdropPath)
        }

        let stillRef: String?
        if existingEpisode == nil {
            stillRef = await savePoster(match.episode.stillPath)
        } else {
            stillRef = nil
        }

        let seriesPeopleJSON = Self.peopleJSON(match.series.people)
        let seriesRuntimeMs = match.series.runtimeMinutes.map { $0 * 60_000 }
        let episodeTitle = match.episode.name.isEmpty ? "Episode \(episodeNumber)" : match.episode.name
        let episodeRuntimeMs = match.episode.runtimeMinutes.map { $0 * 60_000 }

        try? media.db.transaction {
            let seriesId: Int
            if let existing = existingSeries, let id = existing.id {
                media.updateEntryMetadata(
                    id,
                    title: match.series.title.isEmpty ? nil : match.series.title,
                    year: match.series.year,
                    communityRating: match.series.rating,
                    overview: match.series.overview,
                    posterRef: existing.posterRef,
                    backdropRef: seriesBackdropRef,
                    peopleJson: seriesPeopleJSON,
                    runtimeMs: seriesRuntimeMs
                )
                seriesId = id
            } else {
                seriesId = media.insertEntry(EntryRow(
                    kind: "series",
                    tmdbId: seriesKey,
                    title: match.series.title,
                    year: match.series.year,
                    communityRating: match.series.rating,
                    overview: match.series.overview,
                    posterRef: seriesPosterRef,
                    backdropRef: seriesBackdropRef,
                    peopleJson: seriesPeopleJSON
                ))
            }

            let seasonId: Int
            if let season = existingSeason ?? findSeasonEntry(seriesId: seriesId, season: seasonNumber), let id = season.id {
                seasonId = id
            } else {
                seasonId = media.insertEntry(EntryRow(
                    kind: "season",
                    title: "Season \(seasonNumber)",
                    posterRef: seriesPosterRef,
                    parentEntryId: seriesId,
                    indexNumber: seasonNumber
                ))
            }

            let episodeId: Int
            if let existing = existingEpisode ?? findEpisodeEntry(seasonId: seasonId, episodeNumber: episodeNumber),
               let existingId = existing.id {
                media.updateEntryMetadata(
                    existingId,
                    title: episodeTitle,
                    communityRating: match.episode.rating,
                    overview: match.episode.overview,
                    runtimeMs: episodeRuntimeMs
                )
                episodeId = existingId
            } else {
                episodeId = media.insertEntry(EntryRow(
                    kind: "episode",
                    title: episodeTitle,
                    communityRating: match.episode.rating,
                    overview: match.episode.overview,
                    backdropRef: stillRef,
                    parentEntryId: seasonId,
                    indexNumber: episodeNumber,
                    runtimeMs: episodeRuntimeMs
                ))
            }

            upsertVersion(target: target, entryId: episodeId)
        }
        return .matched
    }

    // MARK: - Helpers

    private func findSeasonEntry(seriesId: Int, season: Int) -> EntryRow? {
        media.children(seriesId).first { $0.kind == "season" && $0.indexNumber == season }
    }

    private func findEpisodeEntry(seasonId: Int, episodeNumber: Int) -> EntryRow? {
        media.children(seasonId).first { $0.indexNumber == episodeNumber }
    }

    private func upsertFallback(target: ScrapeTarget, fallback: FileFallbackEntry) {
        try? media.db.transaction {
            let entryId: Int
            if let existing = media.versionFor(target.sourceId, target.remoteKey) {
                entryId = existing.entryId
                media.updateEntryMetadata(entryId, title: fallback.title)
            } else {
                entryId = media.insertEntry(EntryRow(
                    kind: fallback.kind,
                    title: fallback.title,
                    year: fallback.year
                ))
            }
            upsertVersion(target: target, entryId: entryId)
        }
    }

    private func upsertVersion(target: ScrapeTarget, entryId: Int) {
        media.upsertVersion(VersionRow(
            entryId: entryId,
            sourceId: target.sourceId,
            remoteKey: target.remoteKey,
            container: target.container,
            fileSize: target.fileSize,
            fileModifiedAt: target.fileModifiedAt,
            fileEtag: target.fileEtag
        ))
    }

    private func savePoster(_ tmdbPath: String?) async -> String? {
        guard let tmdbPath, !tmdbPath.isEmpty else { return nil }
        return await posters.save(urlString: tmdbImageUrl(tmdbPath))
    }

    private static func peopleJSON(_ people: [TmdbPerson]) -> String {
        guard let data = try? JSONEncoder().encode(people),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }
}
