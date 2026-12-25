import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaLearning
import LexinemaScraper
import LexinemaSources
import Observation

/// Observable local library, scraping queue, and favorites/played actions.
@Observable
@MainActor
public final class LibraryState {
    // MARK: - Observable state

    public private(set) var localMovies: [EntryRow] = []
    public private(set) var localSeries: [EntryRow] = []
    public private(set) var localWatching: [QueueItem] = []
    public private(set) var isScraping = false
    public private(set) var scrapePendingCount = 0
    public private(set) var lastScrapeSummary: ScrapeRunSummary?

    // MARK: - Dependencies

    @ObservationIgnored public let media: MediaRepository
    @ObservationIgnored public let scrapeQueue: ScrapeQueueRepository
    @ObservationIgnored public let remoteFavorites: RemoteFavoritesRepository
    @ObservationIgnored public let favoriteService: FavoriteService
    @ObservationIgnored public let playedService: PlayedService
    @ObservationIgnored public let mediaItemActions: MediaItemActions
    @ObservationIgnored public let posterStore: PosterStore
    @ObservationIgnored public let revealService: RevealInFileManager
    @ObservationIgnored private let httpTransport: any HTTPTransport
    @ObservationIgnored private let videoSizeProbe: any VideoSizeProbe
    @ObservationIgnored private let log: AppLog?

    @ObservationIgnored public private(set) var scraperPipeline: ScraperPipeline
    @ObservationIgnored public private(set) var scrapeRunner: ScrapeTaskRunner

    public init(
        media: MediaRepository,
        scrapeQueue: ScrapeQueueRepository,
        remoteFavorites: RemoteFavoritesRepository,
        posterStore: PosterStore,
        revealService: RevealInFileManager,
        httpTransport: any HTTPTransport = URLSessionHTTPTransport(),
        videoSizeProbe: any VideoSizeProbe = FfmpegVideoSizeProbe(),
        tmdbApiKey: String? = nil,
        log: AppLog? = nil
    ) {
        self.media = media
        self.scrapeQueue = scrapeQueue
        self.remoteFavorites = remoteFavorites
        self.favoriteService = FavoriteService(repository: remoteFavorites)
        self.playedService = PlayedService(media: media)
        self.mediaItemActions = MediaItemActions(favorites: remoteFavorites, media: media)
        self.posterStore = posterStore
        self.revealService = revealService
        self.httpTransport = httpTransport
        self.videoSizeProbe = videoSizeProbe
        self.log = log

        let pipeline = Self.buildPipeline(
            media: media,
            posters: posterStore,
            tmdbApiKey: tmdbApiKey,
            transport: httpTransport
        )
        self.scraperPipeline = pipeline
        self.scrapeRunner = ScrapeTaskRunner(queue: scrapeQueue, pipeline: pipeline)
    }

    // MARK: - Refresh

    /// Reload local movies, series, watching queue, and pending scrape count from SQLite.
    public func refreshLocalLibrary() {
        let rows = media.libraryRows(topLevelOnly: true, limit: 500)
        var movies: [EntryRow] = []
        var series: [EntryRow] = []
        for row in rows {
            guard let entry = media.entryById(row.entryId) else { continue }
            if entry.kind == "series" {
                series.append(entry)
            } else {
                movies.append(entry)
            }
        }
        localMovies = movies
        localSeries = series

        let watchingRows = media.libraryRows(topLevelOnly: false, watching: true, limit: 100)
        localWatching = watchingRows.compactMap { row -> QueueItem? in
            guard let remoteKey = row.remoteKey, !remoteKey.isEmpty else { return nil }
            let target: StreamTarget
            if remoteKey.hasPrefix("http://") || remoteKey.hasPrefix("https://") {
                target = StreamTarget(url: remoteKey)
            } else {
                target = StreamTarget(localPath: remoteKey)
            }
            return QueueItem(
                key: "entry:\(row.entryId)",
                title: row.title,
                target: target,
                posterUrl: row.posterRef,
                sourceId: row.sourceId.map { "\($0)" },
                remoteItemId: remoteKey,
                startPosition: row.positionMs > 0 ? TimeInterval(row.positionMs) / 1000.0 : nil,
                entryKind: row.kind,
                year: row.year,
                overview: row.overview
            )
        }

        let counts = scrapeQueue.statusCounts()
        scrapePendingCount = counts[ScrapeStatus.pending.rawValue] ?? 0
    }

    // MARK: - Local scanning & Scraping

    /// Scan a local directory source and enqueue newly discovered playable files.
    @discardableResult
    public func enqueueLocalScan(source: SourceConfig) async -> Int {
        guard source.kind == .local, let sourceRowId = Int(source.id) else { return 0 }
        let local = LocalSource(config: source)
        var enqueued = 0
        var stack = local.rootPaths

        while let dir = stack.popLast() {
            guard let entries = try? await local.list(dir) else { continue }
            for entry in entries {
                if entry.isDir {
                    stack.append(entry.path)
                } else if entry.playable {
                    let attrs = try? FileManager.default.attributesOfItem(atPath: entry.path)
                    let size = (attrs?[.size] as? NSNumber)?.intValue
                    let modDate = (attrs?[.modificationDate] as? Date).map {
                        ISO8601DateFormatter().string(from: $0)
                    }
                    scrapeQueue.enqueue(
                        sourceId: sourceRowId,
                        remoteKey: entry.path,
                        fileSize: size,
                        fileModifiedAt: modDate
                    )
                    enqueued += 1
                }
            }
        }
        refreshLocalLibrary()
        return enqueued
    }

    /// Execute one single-flight scrape batch and refresh local library state.
    @discardableResult
    public func runScrapeOnce(limit: Int = 20) async -> ScrapeRunSummary {
        guard !isScraping else { return ScrapeRunSummary() }
        isScraping = true
        defer { isScraping = false }

        let summary = await scrapeRunner.runOnce(limit: limit)
        lastScrapeSummary = summary
        refreshLocalLibrary()
        return summary
    }

    /// Backfill missing video dimensions (`width`/`height`) for local media versions.
    @discardableResult
    public func runVideoSizeBackfill(limit: Int = 20) async -> Int {
        let backfill = VideoSizeBackfill(
            media: media,
            probe: videoSizeProbe,
            resolve: { _, remoteKey in
                guard !remoteKey.isEmpty, FileManager.default.fileExists(atPath: remoteKey) else {
                    return nil
                }
                return SizeProbeTarget(url: remoteKey)
            }
        )
        let updated = await backfill.runOnce(limit: limit)
        if updated > 0 {
            refreshLocalLibrary()
        }
        return updated
    }

    /// Rebuild `ScraperPipeline` & `ScrapeTaskRunner` when the TMDB API key changes.
    public func rebuildScraperPipeline(tmdbApiKey: String?) {
        let pipeline = Self.buildPipeline(
            media: media,
            posters: posterStore,
            tmdbApiKey: tmdbApiKey,
            transport: httpTransport
        )
        scraperPipeline = pipeline
        scrapeRunner = ScrapeTaskRunner(queue: scrapeQueue, pipeline: pipeline)
    }

    // MARK: - Favorite / Played / Reveal

    /// Toggle favorite for either a remote server item or a local library entry.
    @discardableResult
    public func toggleFavorite(
        entryId: Int? = nil,
        remoteSource: JellyfinEmbySource? = nil,
        sourceRowId: Int? = nil,
        remoteItemId: String? = nil,
        favorite: Bool
    ) async throws -> Bool {
        if let remoteSource, let sourceRowId, let remoteItemId {
            return try await mediaItemActions.toggleFavorite(
                source: remoteSource,
                sourceRowId: sourceRowId,
                itemId: remoteItemId,
                favorite: favorite
            )
        }
        if let entryId {
            media.setFavorite(entryId, favorite)
            refreshLocalLibrary()
        }
        return favorite
    }

    /// Toggle played status for either a remote server item or a local library entry.
    @discardableResult
    public func togglePlayed(
        entryId: Int? = nil,
        remoteSource: JellyfinEmbySource? = nil,
        remoteItemId: String? = nil,
        played: Bool
    ) async throws -> Bool {
        if let remoteSource, let remoteItemId {
            return try await mediaItemActions.setPlayed(
                source: remoteSource,
                itemId: remoteItemId,
                played: played,
                entryId: entryId
            )
        }
        if let entryId {
            media.setPlayedFlag(entryId, played)
            refreshLocalLibrary()
        }
        return played
    }

    public func revealInFinder(path: String) {
        revealService.reveal(path)
    }

    // MARK: - Helpers

    private static func buildPipeline(
        media: MediaRepository,
        posters: PosterStore,
        tmdbApiKey: String?,
        transport: any HTTPTransport
    ) -> ScraperPipeline {
        let trimmed = tmdbApiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let scraper: (any MediaScraper)?
        if !trimmed.isEmpty,
           let gateway = try? HttpTmdbGateway(apiKey: trimmed, transport: transport) {
            scraper = TmdbMediaScraper(gateway: gateway)
        } else {
            scraper = nil
        }
        return ScraperPipeline(media: media, posters: posters, scraper: scraper)
    }
}
