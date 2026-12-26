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
    public private(set) var localLibraryRows: [LibraryEntryRow] = []
    public private(set) var localFavoriteRows: [LibraryEntryRow] = []
    public private(set) var localAllRows: [LibraryEntryRow] = []
    public private(set) var librarySnapshotVersion: Int = 0
    public private(set) var isScraping = false
    public private(set) var scrapePendingCount = 0
    public private(set) var lastScrapeSummary: ScrapeRunSummary?

    @ObservationIgnored private var refreshSeq: Int = 0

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

    private struct LibrarySnapshot: Sendable {
        let libraryRows: [LibraryEntryRow]
        let favoriteRows: [LibraryEntryRow]
        let allRows: [LibraryEntryRow]
        let movies: [EntryRow]
        let series: [EntryRow]
        let watching: [QueueItem]
        let scrapePendingCount: Int
    }

    /// Reload local library snapshots, movies, series, watching queue, and pending
    /// scrape count from SQLite without N+1 `entryById` queries.
    public func refreshLocalLibrary() {
        refreshSeq += 1
        let snapshot = Self.fetchSnapshot(media: media, scrapeQueue: scrapeQueue)
        applySnapshot(snapshot)
    }

    /// Asynchronously reload local library snapshots off the main actor, guarding
    /// against out-of-order writes via `refreshSeq`.
    public func refreshLocalLibraryAsync() {
        refreshSeq += 1
        let seq = refreshSeq
        let mediaRepo = media
        let scrapeRepo = scrapeQueue
        Task.detached(priority: .userInitiated) { [weak self] in
            let snapshot = Self.fetchSnapshot(media: mediaRepo, scrapeQueue: scrapeRepo)
            await MainActor.run { [weak self] in
                guard let self, self.refreshSeq == seq else { return }
                self.applySnapshot(snapshot)
            }
        }
    }

    /// Awaitable variant of `refreshLocalLibraryAsync()` used during cold-start bootstrap.
    func refreshLocalLibraryAndWait() async {
        refreshSeq += 1
        let seq = refreshSeq
        let mediaRepo = media
        let scrapeRepo = scrapeQueue
        let snapshot = await Task.detached(priority: .userInitiated) {
            Self.fetchSnapshot(media: mediaRepo, scrapeQueue: scrapeRepo)
        }.value
        guard refreshSeq == seq else { return }
        applySnapshot(snapshot)
    }

    private func applySnapshot(_ snapshot: LibrarySnapshot) {
        localLibraryRows = snapshot.libraryRows
        localFavoriteRows = snapshot.favoriteRows
        localAllRows = snapshot.allRows
        localMovies = snapshot.movies
        localSeries = snapshot.series
        localWatching = snapshot.watching
        scrapePendingCount = snapshot.scrapePendingCount
        librarySnapshotVersion += 1
    }

    private nonisolated static func fetchSnapshot(
        media: MediaRepository,
        scrapeQueue: ScrapeQueueRepository
    ) -> LibrarySnapshot {
        let libraryRows = media.libraryRows(topLevelOnly: true, limit: 1000)
        let favoriteRows = media.libraryRows(topLevelOnly: false, favorite: true, limit: 200)
        let allRows = media.libraryRows(topLevelOnly: false, limit: 1000)

        var movies: [EntryRow] = []
        var series: [EntryRow] = []
        movies.reserveCapacity(libraryRows.count)
        for row in libraryRows {
            let entry = entryRow(from: row)
            if row.kind == "series" {
                series.append(entry)
            } else {
                movies.append(entry)
            }
        }

        let watchingRows = media.libraryRows(topLevelOnly: false, watching: true, limit: 100)
        let watching = watchingRows.compactMap { row -> QueueItem? in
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
        let pending = counts[ScrapeStatus.pending.rawValue] ?? 0

        return LibrarySnapshot(
            libraryRows: libraryRows,
            favoriteRows: favoriteRows,
            allRows: allRows,
            movies: movies,
            series: series,
            watching: watching,
            scrapePendingCount: pending
        )
    }

    private nonisolated static func entryRow(from row: LibraryEntryRow) -> EntryRow {
        EntryRow(
            id: row.entryId,
            kind: row.kind,
            tmdbId: row.tmdbId,
            title: row.title,
            year: row.year,
            communityRating: row.rating,
            overview: row.overview,
            posterRef: row.posterRef,
            backdropRef: row.backdropRef,
            parentEntryId: row.parentEntryId,
            indexNumber: row.indexNumber,
            runtimeMs: row.runtimeMs,
            addedAt: row.addedAt
        )
    }

    // MARK: - Local scanning & Scraping

    /// Scan a local directory source off the main actor and enqueue newly
    /// discovered playable files in a single SQLite transaction.
    @discardableResult
    public func enqueueLocalScan(source: SourceConfig) async -> Int {
        guard source.kind == .local, let sourceRowId = Int(source.id) else { return 0 }
        let queueRepo = scrapeQueue
        let enqueued = await Task.detached(priority: .utility) {
            let local = LocalSource(config: source)
            var stack = local.rootPaths
            var batch: [ScrapeEnqueueItem] = []
            let fm = FileManager.default
            let isoStyle = Date.ISO8601FormatStyle()

            while let dir = stack.popLast() {
                guard let entries = try? await local.list(dir) else { continue }
                for entry in entries {
                    if entry.isDir {
                        stack.append(entry.path)
                    } else if entry.playable {
                        let attrs = try? fm.attributesOfItem(atPath: entry.path)
                        let size = (attrs?[.size] as? NSNumber)?.intValue
                        let modDate = (attrs?[.modificationDate] as? Date).map {
                            $0.formatted(isoStyle)
                        }
                        batch.append(ScrapeEnqueueItem(
                            sourceId: sourceRowId,
                            remoteKey: entry.path,
                            fileSize: size,
                            fileModifiedAt: modDate
                        ))
                    }
                }
            }

            if !batch.isEmpty {
                queueRepo.enqueueBatch(batch)
            }
            return batch.count
        }.value

        if enqueued > 0 {
            refreshLocalLibraryAsync()
        }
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
            applyOptimisticFavorite(entryId: entryId, favorite: favorite)
            media.setFavorite(entryId, favorite)
            refreshLocalLibraryAsync()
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
            applyOptimisticPlayed(entryId: entryId, played: played)
            media.setPlayedFlag(entryId, played)
            refreshLocalLibraryAsync()
        }
        return played
    }

    private func applyOptimisticFavorite(entryId: Int, favorite: Bool) {
        var changed = false
        if let idx = localLibraryRows.firstIndex(where: { $0.entryId == entryId }) {
            localLibraryRows[idx].favorite = favorite
            changed = true
        }
        var updatedRow: LibraryEntryRow?
        if let idx = localAllRows.firstIndex(where: { $0.entryId == entryId }) {
            localAllRows[idx].favorite = favorite
            updatedRow = localAllRows[idx]
            changed = true
        }
        if favorite {
            if !localFavoriteRows.contains(where: { $0.entryId == entryId }),
               let row = updatedRow ?? localLibraryRows.first(where: { $0.entryId == entryId }) {
                localFavoriteRows.insert(row, at: 0)
                changed = true
            }
        } else {
            let before = localFavoriteRows.count
            localFavoriteRows.removeAll(where: { $0.entryId == entryId })
            if localFavoriteRows.count != before { changed = true }
        }
        if changed {
            librarySnapshotVersion += 1
        }
    }

    private func applyOptimisticPlayed(entryId: Int, played: Bool) {
        var changed = false
        if let idx = localLibraryRows.firstIndex(where: { $0.entryId == entryId }) {
            localLibraryRows[idx].played = played
            changed = true
        }
        if let idx = localAllRows.firstIndex(where: { $0.entryId == entryId }) {
            localAllRows[idx].played = played
            changed = true
        }
        if let idx = localFavoriteRows.firstIndex(where: { $0.entryId == entryId }) {
            localFavoriteRows[idx].played = played
            changed = true
        }
        if played {
            let key = "entry:\(entryId)"
            let before = localWatching.count
            localWatching.removeAll(where: { $0.key == key })
            if localWatching.count != before { changed = true }
        }
        if changed {
            librarySnapshotVersion += 1
        }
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
