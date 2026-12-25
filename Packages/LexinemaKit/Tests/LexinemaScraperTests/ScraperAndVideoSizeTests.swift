import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaSources
import XCTest
@testable import LexinemaScraper

private final class ScraperMockHTTP: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [HTTPRequest] = []
    private let handler: @Sendable (HTTPRequest) async throws -> HTTPResponse

    init(_ handler: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) {
        self.handler = handler
    }

    var requests: [HTTPRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _requests
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock {
            _requests.append(request)
        }
        return try await handler(request)
    }
}

private final class ReleaseTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _count
    }
    func increment() {
        lock.lock()
        _count += 1
        lock.unlock()
    }
}

final class ScraperAndVideoSizeTests: XCTestCase {
    private var tempDir: URL!
    private var db: LexinemaDatabase!
    private var media: MediaRepository!
    private var queue: ScrapeQueueRepository!
    private var sourceId: Int!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_scraper_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        db = try LexinemaDatabase.open(tempDir.appendingPathComponent("test.sqlite").path)
        media = MediaRepository(db)
        queue = ScrapeQueueRepository(db)
        sourceId = SourcesRepository(db).insert(SourceRow(type: "local", name: "Local"))
    }

    override func tearDownWithError() throws {
        db.close()
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Naming & MediaNameParser

    func testCleanDateTimeAndCleanString() {
        let ymd = cleanDateTime("Show 2020 05 13")
        XCTAssertEqual(ymd, CleanDateTime(year: 2020, month: 5, day: 13))
        let dmy = cleanDateTime("13-05-2020")
        XCTAssertEqual(dmy, CleanDateTime(year: 2020, month: 5, day: 13))
        XCTAssertNil(cleanDateTime("no date here"))

        XCTAssertEqual(cleanString("Inception 2010 1080p BluRay x264-AMIABLE"), CleanStringResult(name: "Inception", year: 2010))
        XCTAssertEqual(cleanString("The Matrix 1999 1080p"), CleanStringResult(name: "The Matrix", year: 1999))
        XCTAssertEqual(cleanString("Some Random Film"), CleanStringResult(name: "Some Random Film", year: nil))
    }

    func testMediaNameParserMoviesAndMultiSeasonEpisodes() {
        let movie = parseMediaName("Inception.2010.1080p.BluRay.x264-AMIABLE.mkv")
        XCTAssertEqual(movie.title, "Inception")
        XCTAssertEqual(movie.year, 2010)
        XCTAssertFalse(movie.isEpisode)

        let movieYearBare = parseMediaPath("/media/1917.mkv")
        XCTAssertFalse(movieYearBare.isEpisode)
        XCTAssertEqual(movieYearBare.title, "1917")

        let ep = parseMediaName("The.Office.US.S03E12.720p.WEB-DL.mkv")
        XCTAssertTrue(ep.isEpisode)
        XCTAssertEqual(ep.season, 3)
        XCTAssertEqual(ep.episode, 12)
        XCTAssertTrue(ep.title.contains("The Office US"))

        let multiEp = parseMediaPath("/shows/Breaking.Bad.S02E01-E02.1080p.mkv")
        XCTAssertEqual(multiEp.season, 2)
        XCTAssertEqual(multiEp.episode, 1)
        XCTAssertEqual(multiEp.endingEpisode, 2)

        let altEp = parseMediaName("Friends 2x05.mp4")
        XCTAssertEqual(altEp.season, 2)
        XCTAssertEqual(altEp.episode, 5)

        let withYear = parseMediaPath("/media/Firefly.2002.S01E01.mkv")
        XCTAssertEqual(withYear.title, "Firefly")
        XCTAssertEqual(withYear.year, 2002)
        XCTAssertEqual(withYear.season, 1)
    }

    func testMediaNameParserFolderBacktrackSpecialsAndChineseEpisodes() {
        let seasonFolder = parseMediaPath("/media/操控游戏/Season 02/05.1080p.mkv")
        XCTAssertTrue(seasonFolder.isEpisode)
        XCTAssertEqual(seasonFolder.title, "操控游戏")
        XCTAssertEqual(seasonFolder.season, 2)
        XCTAssertEqual(seasonFolder.episode, 5)

        let specials = parseMediaPath("/media/Show/Specials/01.mkv")
        XCTAssertEqual(specials.title, "Show")
        XCTAssertEqual(specials.season, 0)
        XCTAssertEqual(specials.episode, 1)

        let cnFull = parseMediaPath("/media/三体 第1季 第03集.mkv")
        XCTAssertTrue(cnFull.isEpisode)
        XCTAssertEqual(cnFull.season, 1)
        XCTAssertEqual(cnFull.episode, 3)

        let cnFolder = parseMediaPath("/media/繁花/第 2 季/第08集.mp4")
        XCTAssertTrue(cnFolder.isEpisode)
        XCTAssertEqual(cnFolder.season, 2)
        XCTAssertEqual(cnFolder.episode, 8)
    }

    // MARK: - TmdbGateway

    func testTmdbGatewayRequiresApiKeyAndCachesTvDetail() async throws {
        XCTAssertThrowsError(try HttpTmdbGateway(apiKey: "")) { error in
            XCTAssertEqual(error as? TmdbConfigurationError, TmdbConfigurationError("A TMDB API key is required."))
        }
        XCTAssertEqual(tmdbImageUrl("/abc.jpg"), "https://image.tmdb.org/t/p/w500/abc.jpg")
        XCTAssertEqual(tmdbImageUrl(nil), "")

        let transport = ScraperMockHTTP { req in
            switch req.url.path {
            case "/3/search/movie":
                return HTTPResponse(statusCode: 200, body: Data(#"{"results":[{"id":27205,"title":"盗梦空间","release_date":"2010-07-16","poster_path":"/p.jpg"}]}"#.utf8))
            case "/3/movie/27205":
                return HTTPResponse(statusCode: 200, body: Data("""
                {"id":27205,"title":"盗梦空间","original_title":"Inception","release_date":"2010-07-16","overview":"Dream heist","vote_average":8.8,"runtime":148,"poster_path":"/p.jpg","backdrop_path":"/b.jpg","external_ids":{"imdb_id":"tt1375666"},"credits":{"cast":[{"name":"Leonardo","character":"Cobb"}],"crew":[{"name":"Christopher Nolan","job":"Director"}]}}
                """.utf8))
            case "/3/search/tv":
                return HTTPResponse(statusCode: 200, body: Data(#"{"results":[{"id":1396,"name":"绝命毒师","first_air_date":"2008-01-20"}]}"#.utf8))
            case "/3/tv/1396":
                return HTTPResponse(statusCode: 200, body: Data("""
                {"id":1396,"name":"绝命毒师","first_air_date":"2008-01-20","vote_average":9.5,"episode_run_time":[45],"poster_path":"/tv.jpg"}
                """.utf8))
            case "/3/tv/1396/season/1/episode/2":
                return HTTPResponse(statusCode: 200, body: Data("""
                {"name":"Cat's in the Bag...","overview":"Ep2","air_date":"2008-01-27","vote_average":8.6,"runtime":48}
                """.utf8))
            case "/3/tv/1396/season/9/episode/9":
                return HTTPResponse(statusCode: 404)
            default:
                return HTTPResponse(statusCode: 500)
            }
        }

        let gw = try HttpTmdbGateway(apiKey: "k", transport: transport)
        let hit = try await gw.searchMovie(query: "Inception", year: 2010)
        XCTAssertEqual(hit?.tmdbId, "27205")
        let movie = try await gw.movieDetail(tmdbId: "27205")
        XCTAssertEqual(movie.imdbId, "tt1375666")
        XCTAssertEqual(movie.runtimeMinutes, 148)
        XCTAssertEqual(movie.people.count, 2)

        let tv1 = try await gw.tvDetail(tmdbId: "1396")
        let tv2 = try await gw.tvDetail(tmdbId: "1396")
        XCTAssertEqual(tv1, tv2)
        XCTAssertEqual(transport.requests.filter { $0.url.path == "/3/tv/1396" }.count, 1)

        let ep = try await gw.episodeDetail(tmdbId: "1396", season: 1, episode: 2)
        XCTAssertEqual(ep?.name, "Cat's in the Bag...")
        let missingEp = try await gw.episodeDetail(tmdbId: "1396", season: 9, episode: 9)
        XCTAssertNil(missingEp)
    }

    // MARK: - PosterStore

    func testPosterStoreSavesReusesAndResolves() async {
        let transport = ScraperMockHTTP { req in
            if req.url.path.hasSuffix(".png") {
                return HTTPResponse(statusCode: 200, body: Data([0x89, 0x50, 0x4E, 0x47]))
            }
            return HTTPResponse(statusCode: 404)
        }
        let store = PosterStore(supportDirectory: tempDir, transport: transport)

        let ref1 = await store.save(urlString: "https://image.tmdb.org/t/p/w500/poster.png")
        XCTAssertNotNil(ref1)
        XCTAssertTrue(ref1!.hasPrefix("metadata/posters/"))
        XCTAssertTrue(ref1!.hasSuffix(".png"))

        let ref2 = await store.save(urlString: "https://image.tmdb.org/t/p/w500/poster.png")
        XCTAssertEqual(ref1, ref2)
        XCTAssertEqual(transport.requests.count, 1)

        let resolved = store.resolve(ref1)
        XCTAssertNotNil(resolved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: resolved!.path))
        let missingPoster = await store.save(urlString: "https://image.tmdb.org/t/p/w500/missing.jpg")
        XCTAssertNil(missingPoster)
        XCTAssertNil(store.resolve("metadata/posters/does_not_exist.jpg"))
    }

    // MARK: - ScraperPipeline & ScrapeTaskRunner

    func testScraperPipelineMovieAndEpisodePersistenceAndFallback() async throws {
        let transport = ScraperMockHTTP { req in
            if req.url.host == "image.tmdb.org" {
                return HTTPResponse(statusCode: 200, body: Data([1, 2, 3, 4]))
            }
            switch req.url.path {
            case "/3/search/movie":
                return HTTPResponse(statusCode: 200, body: Data(#"{"results":[{"id":100,"title":"Dune","release_date":"2021-10-22"}]}"#.utf8))
            case "/3/movie/100":
                return HTTPResponse(statusCode: 200, body: Data(#"{"id":100,"title":"沙丘","release_date":"2021-10-22","poster_path":"/dune.jpg","runtime":155}"#.utf8))
            case "/3/search/tv":
                return HTTPResponse(statusCode: 200, body: Data(#"{"results":[{"id":200,"name":"Severance","first_air_date":"2022-02-18"}]}"#.utf8))
            case "/3/tv/200":
                return HTTPResponse(statusCode: 200, body: Data(#"{"id":200,"name":"人生切割术","first_air_date":"2022-02-18","poster_path":"/sev.jpg"}"#.utf8))
            case "/3/tv/200/season/1/episode/1":
                return HTTPResponse(statusCode: 200, body: Data(#"{"name":"Good News About Hell","overview":"Pilot","runtime":57}"#.utf8))
            default:
                return HTTPResponse(statusCode: 404)
            }
        }

        let posters = PosterStore(supportDirectory: tempDir, transport: transport)
        let gw = try HttpTmdbGateway(apiKey: "demo", transport: transport)
        let pipeline = ScraperPipeline(media: media, posters: posters, scraper: TmdbMediaScraper(gateway: gw))

        // Movie matched.
        let mOutcome = try await pipeline.process(ScrapeTarget(sourceId: sourceId, remoteKey: "/movies/Dune.2021.1080p.mkv", container: "mkv"))
        XCTAssertEqual(mOutcome, .matched)
        let movieEntry = media.entryByTmdb("100")
        XCTAssertEqual(movieEntry?.title, "沙丘")
        XCTAssertEqual(movieEntry?.runtimeMs, 155 * 60_000)
        XCTAssertNotNil(posters.resolve(movieEntry?.posterRef))

        // Episode matched -> series (`tv.200`) -> season 1 -> episode 1 hierarchy.
        let eOutcome = try await pipeline.process(ScrapeTarget(sourceId: sourceId, remoteKey: "/tv/Severance.S01E01.mkv", container: "mkv"))
        XCTAssertEqual(eOutcome, .matched)
        let seriesEntry = media.entryByTmdb("tv.200")
        XCTAssertEqual(seriesEntry?.kind, "series")
        let seasons = media.children(seriesEntry!.id!)
        XCTAssertEqual(seasons.count, 1)
        XCTAssertEqual(seasons[0].indexNumber, 1)
        let episodes = media.children(seasons[0].id!)
        XCTAssertEqual(episodes.count, 1)
        XCTAssertEqual(episodes[0].title, "Good News About Hell")

        // No scraper (no API key) -> filename fallback.
        let fallbackPipeline = ScraperPipeline(media: media, posters: posters, scraper: nil)
        let fOutcome = try await fallbackPipeline.process(ScrapeTarget(sourceId: sourceId, remoteKey: "/movies/Unknown.Film.2024.mkv"))
        XCTAssertEqual(fOutcome, .fallback)
        let ver = media.versionFor(sourceId, "/movies/Unknown.Film.2024.mkv")
        let entry = media.entryById(ver!.entryId)
        XCTAssertEqual(entry?.title, "Unknown Film")
        XCTAssertEqual(entry?.year, 2024)
        XCTAssertEqual(fallbackPeopleJSON(), "[]")
    }

    func testScrapeTaskRunnerAdvancesQueueAndSummarizes() async throws {
        let posters = PosterStore(supportDirectory: tempDir)
        let pipeline = ScraperPipeline(media: media, posters: posters, scraper: nil)
        let runner = ScrapeTaskRunner(queue: queue, pipeline: pipeline)

        // Empty batch returns zeros.
        let empty = await runner.runOnce()
        XCTAssertEqual(empty, ScrapeRunSummary())

        queue.enqueue(sourceId: sourceId, remoteKey: "/movies/Alpha.2020.mkv")
        queue.enqueue(sourceId: sourceId, remoteKey: "/shows/Beta.S01E02.mkv")
        let summary = await runner.runOnce(limit: 10)
        XCTAssertEqual(summary.total, 2)
        XCTAssertEqual(summary.fallback, 2)
        XCTAssertEqual(summary.failed, 0)
        XCTAssertEqual(queue.task(sourceId, "/movies/Alpha.2020.mkv")?.status, "done")
        XCTAssertEqual(queue.task(sourceId, "/shows/Beta.S01E02.mkv")?.status, "done")
    }

    // MARK: - VideoSizeProbe & VideoSizeBackfill (real synthetic MP4)

    func testVideoSizeProbeAndBackfillWithSyntheticMP4() async throws {
        let mp4URL = tempDir.appendingPathComponent("tiny.mp4")
        try Self.makeTinyMP4(at: mp4URL, width: 320, height: 240, frameCount: 15)

        let probe = FfmpegVideoSizeProbe()
        let size = await probe.probe(pathOrURL: mp4URL.path)
        XCTAssertEqual(size?.width, 320)
        XCTAssertEqual(size?.height, 240)
        XCTAssertGreaterThan(size?.durationMs ?? 0, 0)

        // Missing file returns nil without throwing.
        let missing = await probe.probe(pathOrURL: tempDir.appendingPathComponent("nope.mp4").path)
        XCTAssertNil(missing)

        // Seed two media versions missing dimensions: one resolvable, one not.
        let entryId = media.insertEntry(EntryRow(kind: "movie", title: "Tiny"))
        media.insertVersion(VersionRow(entryId: entryId, sourceId: sourceId, remoteKey: "/tiny.mp4"))
        media.insertVersion(VersionRow(entryId: entryId, sourceId: sourceId, remoteKey: "/missing.mp4"))

        let tracker = ReleaseTracker()
        let backfill = VideoSizeBackfill(media: media, probe: probe) { _, key in
            if key == "/tiny.mp4" {
                return SizeProbeTarget(url: mp4URL.path) {
                    tracker.increment()
                }
            }
            return nil
        }

        let filled = await backfill.runOnce(limit: 10)
        XCTAssertEqual(filled, 1)
        XCTAssertEqual(tracker.count, 1)

        let updated = media.versionFor(sourceId, "/tiny.mp4")
        XCTAssertEqual(updated?.width, 320)
        XCTAssertEqual(updated?.height, 240)
        XCTAssertNil(media.versionFor(sourceId, "/missing.mp4")?.width)
    }

    func testEpisodePathParserBracketAndNaturalLanguageForms() {
        let natural = parseEpisodePath("/shows/Dark/Season 2 Episode 4.mkv")
        XCTAssertEqual(natural?.seasonNumber, 2)
        XCTAssertEqual(natural?.episodeNumber, 4)

        let bracket = parseEpisodePath("/anime/[SubGroup] Frieren [12].mkv")
        XCTAssertEqual(bracket?.seriesName, "Frieren")
        XCTAssertEqual(bracket?.episodeNumber, 12)

        let bare = parseEpisodePath("/Show/12 - The One.mkv")
        XCTAssertNil(bare?.seasonNumber)
        XCTAssertEqual(bare?.episodeNumber, 12)
    }

    func testFileFallbackForMovieAndEpisode() {
        let movie = fileFallback(for: ParsedMediaName(title: "Solo Film", year: 2023))
        XCTAssertEqual(movie.kind, "movie")
        XCTAssertEqual(movie.title, "Solo Film")
        XCTAssertEqual(movie.year, 2023)

        let ep = fileFallback(for: ParsedMediaName(title: "Demo", year: 2022, season: 1, episode: 5))
        XCTAssertEqual(ep.kind, "episode")
        XCTAssertEqual(ep.title, "Demo S01E05")
        XCTAssertEqual(ep.seasonNumber, 1)
        XCTAssertEqual(ep.episodeNumber, 5)
    }

    func testTmdbGatewayThrowsOnNon200AndInvalidJson() async throws {
        let gw500 = try HttpTmdbGateway(apiKey: "k", transport: ScraperMockHTTP { _ in HTTPResponse(statusCode: 500) })
        do {
            _ = try await gw500.searchMovie(query: "Dune")
            XCTFail("Expected TmdbError")
        } catch let err as TmdbError {
            XCTAssertTrue(err.message.contains("500"))
        }

        let gwBad = try HttpTmdbGateway(apiKey: "k", transport: ScraperMockHTTP { _ in
            HTTPResponse(statusCode: 200, body: Data("not-json".utf8))
        })
        do {
            _ = try await gwBad.movieDetail(tmdbId: "1")
            XCTFail("Expected TmdbError")
        } catch let err as TmdbError {
            XCTAssertTrue(err.message.contains("invalid JSON"))
        }
    }

    func testTmdbMediaScraperTreatsErrorsAsMisses() async throws {
        let gw = try HttpTmdbGateway(apiKey: "k", transport: ScraperMockHTTP { _ in throw URLError(.timedOut) })
        let scraper = TmdbMediaScraper(gateway: gw)
        let movie = await scraper.scrapeMovie(ParsedMediaName(title: "Offline"))
        XCTAssertNil(movie)
        let ep = await scraper.scrapeEpisode(ParsedMediaName(title: "Offline", season: 1, episode: 1))
        XCTAssertNil(ep)
    }

    func testScraperPipelineEnrichesExistingMovieEntry() async throws {
        let entryId = media.insertEntry(EntryRow(kind: "movie", tmdbId: "777", title: "Old Title"))
        let transport = ScraperMockHTTP { req in
            if req.url.path == "/3/search/movie" {
                return HTTPResponse(statusCode: 200, body: Data(#"{"results":[{"id":777,"title":"New Title"}]}"#.utf8))
            }
            if req.url.path == "/3/movie/777" {
                return HTTPResponse(statusCode: 200, body: Data(#"{"id":777,"title":"New Title","release_date":"2024-01-01","overview":"Updated"}"#.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }
        let pipeline = ScraperPipeline(
            media: media,
            posters: PosterStore(supportDirectory: tempDir, transport: transport),
            scraper: TmdbMediaScraper(gateway: try HttpTmdbGateway(apiKey: "k", transport: transport))
        )
        let outcome = try await pipeline.process(ScrapeTarget(sourceId: sourceId, remoteKey: "/movies/New.Title.2024.mkv"))
        XCTAssertEqual(outcome, .matched)
        XCTAssertEqual(media.entryById(entryId)?.title, "New Title")
        XCTAssertEqual(media.entryById(entryId)?.overview, "Updated")
    }

    func testVideoSizeBackfillSwallowsReleaseFailure() async {
        let entryId = media.insertEntry(EntryRow(kind: "movie", title: "Rel"))
        media.insertVersion(VersionRow(entryId: entryId, sourceId: sourceId, remoteKey: "/rel.mp4"))

        struct StubProbe: VideoSizeProbe {
            func probe(pathOrURL: String, headers: [String: String]) async -> VideoSize? {
                VideoSize(width: 1920, height: 1080)
            }
        }
        let backfill = VideoSizeBackfill(media: media, probe: StubProbe()) { _, _ in
            SizeProbeTarget(url: "/tmp/fake.mp4") {
                throw NSError(domain: "ReleaseFail", code: 1)
            }
        }
        let filled = await backfill.runOnce(limit: 5)
        XCTAssertEqual(filled, 1)
        XCTAssertEqual(media.versionFor(sourceId, "/rel.mp4")?.width, 1920)
        XCTAssertEqual(media.versionFor(sourceId, "/rel.mp4")?.height, 1080)
    }

    func testScrapeQueueMarksFailedWhenPipelineFailsAndTracksAttempts() async {
        queue.enqueue(sourceId: sourceId, remoteKey: "/bad.mkv")
        queue.markFailed(sourceId, "/bad.mkv", error: "boom")
        let task = queue.task(sourceId, "/bad.mkv")
        XCTAssertEqual(task?.status, "failed")
        XCTAssertEqual(task?.attempts, 1)
        XCTAssertEqual(task?.error, "boom")
    }

    // MARK: - Synthetic MP4 helper

    private static func makeTinyMP4(at url: URL, width: Int, height: Int, frameCount: Int) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "TestMP4", code: 1)
        }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else {
            throw NSError(domain: "TestMP4", code: 2)
        }
        for i in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                usleep(1000)
            }
            var maybeBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &maybeBuffer)
            guard let buffer = maybeBuffer else {
                throw NSError(domain: "TestMP4", code: 3)
            }
            let pts = CMTime(value: CMTimeValue(i), timescale: 30)
            adaptor.append(buffer, withPresentationTime: pts)
        }
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        if writer.status != .completed {
            throw writer.error ?? NSError(domain: "TestMP4", code: 4)
        }
    }
}
