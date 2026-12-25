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
        var entry = media.entryByTmdb(tmdbKey)
        let posterRef: String?
        if let existing = entry?.posterRef {
            posterRef = existing
        } else {
            posterRef = await savePoster(match.posterPath)
        }

        if let existing = entry {
            await enrichEntry(existing, detail: match, posterRef: posterRef)
        } else {
            let backdropRef = await savePoster(match.backdropPath)
            let id = media.insertEntry(EntryRow(
                kind: "movie",
                tmdbId: tmdbKey,
                imdbId: match.imdbId,
                title: match.title,
                year: match.year,
                communityRating: match.rating,
                overview: match.overview,
                posterRef: posterRef,
                backdropRef: backdropRef,
                peopleJson: Self.peopleJSON(match.people),
                runtimeMs: match.runtimeMinutes.map { $0 * 60_000 }
            ))
            entry = media.entryById(id)
        }

        if let entryId = entry?.id {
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

        var series = media.entryByTmdb(seriesKey)
        if let existing = series {
            await enrichEntry(existing, detail: match.series)
        } else {
            let posterRef = await savePoster(match.series.posterPath)
            let backdropRef = await savePoster(match.series.backdropPath)
            let id = media.insertEntry(EntryRow(
                kind: "series",
                tmdbId: seriesKey,
                title: match.series.title,
                year: match.series.year,
                communityRating: match.series.rating,
                overview: match.series.overview,
                posterRef: posterRef,
                backdropRef: backdropRef,
                peopleJson: Self.peopleJSON(match.series.people)
            ))
            series = media.entryById(id)
        }
        guard let seriesId = series?.id else { return .failed }

        var seasonEntry = findSeasonEntry(seriesId: seriesId, season: seasonNumber)
        if seasonEntry == nil {
            let id = media.insertEntry(EntryRow(
                kind: "season",
                title: "Season \(seasonNumber)",
                posterRef: series?.posterRef,
                parentEntryId: seriesId,
                indexNumber: seasonNumber
            ))
            seasonEntry = media.entryById(id)
        }
        guard let seasonId = seasonEntry?.id else { return .failed }

        let episodeTitle = match.episode.name.isEmpty ? "Episode \(episodeNumber)" : match.episode.name
        var episodeEntry = findEpisodeEntry(seasonId: seasonId, episodeNumber: episodeNumber)
        if let existing = episodeEntry, let existingId = existing.id {
            media.updateEntryMetadata(
                existingId,
                title: episodeTitle,
                communityRating: match.episode.rating,
                overview: match.episode.overview,
                runtimeMs: match.episode.runtimeMinutes.map { $0 * 60_000 }
            )
        } else {
            let stillRef = await savePoster(match.episode.stillPath)
            let id = media.insertEntry(EntryRow(
                kind: "episode",
                title: episodeTitle,
                communityRating: match.episode.rating,
                overview: match.episode.overview,
                backdropRef: stillRef,
                parentEntryId: seasonId,
                indexNumber: episodeNumber,
                runtimeMs: match.episode.runtimeMinutes.map { $0 * 60_000 }
            ))
            episodeEntry = media.entryById(id)
        }

        if let episodeId = episodeEntry?.id {
            upsertVersion(target: target, entryId: episodeId)
        }
        return .matched
    }

    // MARK: - Helpers

    private func enrichEntry(_ entry: EntryRow, detail: TmdbDetail, posterRef: String? = nil) async {
        guard let id = entry.id else { return }
        let resolvedBackdrop: String?
        if let existing = entry.backdropRef {
            resolvedBackdrop = existing
        } else {
            resolvedBackdrop = await savePoster(detail.backdropPath)
        }
        media.updateEntryMetadata(
            id,
            title: detail.title.isEmpty ? nil : detail.title,
            year: detail.year,
            communityRating: detail.rating,
            overview: detail.overview,
            posterRef: posterRef ?? entry.posterRef,
            backdropRef: resolvedBackdrop,
            peopleJson: Self.peopleJSON(detail.people),
            runtimeMs: detail.runtimeMinutes.map { $0 * 60_000 }
        )
    }

    private func findSeasonEntry(seriesId: Int, season: Int) -> EntryRow? {
        media.children(seriesId).first { $0.kind == "season" && $0.indexNumber == season }
    }

    private func findEpisodeEntry(seasonId: Int, episodeNumber: Int) -> EntryRow? {
        media.children(seasonId).first { $0.indexNumber == episodeNumber }
    }

    private func upsertFallback(target: ScrapeTarget, fallback: FileFallbackEntry) {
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
