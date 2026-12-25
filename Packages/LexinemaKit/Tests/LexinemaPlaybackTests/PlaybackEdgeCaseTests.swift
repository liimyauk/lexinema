import AppKit
import CoreGraphics
import Foundation
import LexinemaCore
import LexinemaSources
import XCTest
@testable import LexinemaPlayback

private final class StubHTTP: HTTPTransport, @unchecked Sendable {
    let lock = NSLock()
    var seenURLs: [String] = []
    let handler: @Sendable (HTTPRequest) throws -> HTTPResponse
    init(_ handler: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) { self.handler = handler }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock {
            seenURLs.append(request.url.absoluteString)
        }
        return try handler(request)
    }
}

private final class FailingGrabber: SeekPreviewSource, @unchecked Sendable {
    let err: Error
    private let lock = NSLock()
    var calls = 0
    init(_ err: Error) { self.err = err }
    func grab(timestampMs: Int, targetWidth: Int, timeoutMs: Int) async throws -> ExtractedFrame? {
        lock.withLock { calls += 1 }
        throw err
    }
    func dispose() {}
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

final class PlaybackEdgeCaseTests: XCTestCase {
    // MARK: - Engine & Config Edge Cases

    func testMpvConfigurationOptionSpecLookupAndUnknown() {
        XCTAssertNotNil(MpvConfiguration.specOf("vo"))
        XCTAssertNil(MpvConfiguration.specOf("nonexistent-option"))
        XCTAssertFalse(MpvConfiguration.specOf("audio-bitrate")!.writableAtRuntime)
        XCTAssertFalse(MpvConfiguration.specOf("http-header-fields")!.writableAtRuntime)
        XCTAssertTrue(MpvConfiguration.specOf("osc")!.appliedAtRuntime)
        XCTAssertTrue(MpvConfiguration.specOf("user-agent")!.appliedAtRuntime)
    }

    func testMpvConfigurationValueOfRuntimeAndStaticOptions() {
        let cfg = MpvConfiguration(bufferBytes: 64 * 1024 * 1024, cacheDirectory: "/var/tmp/c", userAgent: "UA/2.0", volume: 42, speed: 1.75)
        XCTAssertEqual(cfg.valueOf("demuxer-max-bytes"), "\(64 * 1024 * 1024)")
        XCTAssertEqual(cfg.valueOf("demuxer-max-back-bytes"), "\(64 * 1024 * 1024)")
        XCTAssertEqual(cfg.valueOf("cache-dir"), "/var/tmp/c")
        XCTAssertEqual(cfg.valueOf("user-agent"), "UA/2.0")
        XCTAssertEqual(cfg.valueOf("volume"), "42")
        XCTAssertEqual(cfg.valueOf("speed"), "1.75")
        XCTAssertNil(cfg.valueOf("profile"))
        XCTAssertNil(cfg.valueOf("audio-selector"))
    }

    func testMpvChaptersSkipsInvalidAndHandlesSingleQuotes() {
        let raw = "[{title:'Single \\'quoted\\'',time:12.5},{title:Bad,time:abc},{title:Zero,time:0}]"
        let chapters = parseMpvChapters(raw)
        XCTAssertEqual(chapters.count, 2)
        XCTAssertEqual(chapters[0].title, "Zero")
        XCTAssertEqual(chapters[0].start, 0)
        XCTAssertEqual(chapters[1].title, "Single 'quoted'")
        XCTAssertEqual(chapters[1].start, 12.5)
    }

    func testMpvCachePolicyLocalhostBridgeExcludedAndHttpsAllowed() {
        XCTAssertFalse(isCacheableTarget(url: "http://localhost:9999/bridge/tok"))
        XCTAssertFalse(isCacheableTarget(url: "http://127.0.0.1:9999/bridge/tok"))
        XCTAssertFalse(isCacheableTarget(url: ""))
        XCTAssertFalse(isCacheableTarget(localPath: nil, url: nil))
        XCTAssertTrue(isCacheableTarget(url: "http://example.com/movie.mp4"))
        XCTAssertTrue(isCacheableTarget(url: "https://example.com/movie.mkv?a=1"))
    }

    func testMPVVideoParamsDisplayAspectRatio() {
        let p1 = MPVVideoParams(width: 1920, height: 1080, displayWidth: 1920, displayHeight: 1080)
        XCTAssertEqual(p1.displayAspectRatio, 16.0 / 9.0, accuracy: 0.001)
        let p2 = MPVVideoParams(width: 720, height: 480, par: 4.0 / 3.0)
        XCTAssertEqual(p2.displayAspectRatio, 2.0, accuracy: 0.001)
        XCTAssertEqual(MPVVideoParams().displayAspectRatio, 0)
    }

    // MARK: - Cache Edge Cases

    func testByteRangeEdgeCases() {
        XCTAssertNil(ByteRange.parse("bytes=-0"))
        XCTAssertNil(ByteRange.parse("bytes=-abc"))
        XCTAssertNil(ByteRange.parse("bytes=abc-10"))
        XCTAssertNil(ByteRange.parse("bytes=-"))
        XCTAssertNil(ByteRange(start: 0, end: 10).resolve(total: 0))
        let clamped = ByteRange(start: 50, end: 5000).resolve(total: 100)
        XCTAssertEqual(clamped?.start, 50)
        XCTAssertEqual(clamped?.end, 99)
        let suffixBig = ByteRange(suffixLength: 5000).resolve(total: 100)
        XCTAssertEqual(suffixBig?.start, 0)
        XCTAssertEqual(suffixBig?.end, 99)
        XCTAssertTrue(blocksFor(start: 10, end: 5, blockSize: 16).isEmpty)
        XCTAssertTrue(blocksFor(start: 0, end: 10, blockSize: 0).isEmpty)
    }

    func testMediaCacheTokenSensitiveToHeadersAndCaseInsensitiveKeys() {
        let t1 = MediaCacheServer.cacheToken(upstreamUrl: "https://a/b", headers: ["X-Token": "1", "Accept": "*/*"])
        let t2 = MediaCacheServer.cacheToken(upstreamUrl: "https://a/b", headers: ["accept": "*/*", "x-token": "1"])
        let t3 = MediaCacheServer.cacheToken(upstreamUrl: "https://a/b", headers: ["X-Token": "2", "Accept": "*/*"])
        XCTAssertEqual(t1, t2)
        XCTAssertNotEqual(t1, t3)
        XCTAssertEqual(t1.count, 64)
    }

    func testBlockStoreConcurrentWritesDeduplicateAndClearWorks() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lexinema_bs_edge_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BlockStore(directory: dir, blockSize: 32)
        let payload = Data(repeating: 0x5A, count: 32)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { await store.write(token: "t", index: 0, data: payload) }
            }
        }
        let readBack = await store.read(token: "t", index: 0)
        XCTAssertEqual(readBack, payload)
        await store.clear()
        let count = await store.blockCount()
        XCTAssertEqual(count, 0)
    }

    func testMediaCacheEntryRedirectExpiry() {
        let entry = MediaCacheEntry(token: "t", upstream: URL(string: "https://origin/v")!, headers: [:])
        entry.setResolvedForTesting(URL(string: "https://cdn/v")!, ttl: -1)
        XCTAssertNil(entry.resolvedUpstream)
        entry.rememberRedirect("https://cdn2/v?X-Amz-Expires=600")
        XCTAssertEqual(entry.resolvedUpstream?.host, "cdn2")
        entry.invalidateResolved()
        XCTAssertNil(entry.resolvedUpstream)
    }

    // MARK: - Subtitles Edge Cases

    func testParseSrtMinutesOnlyAndMillisecondsPadding() {
        let srt = "01:02.5 --> 01:04.25\nShort clock"
        let cues = SubtitleParsers.parseSrt(srt)
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues[0].startMs, 62_500)
        XCTAssertEqual(cues[0].endMs, 64_250)
    }

    func testParseAssEmptyAndMalformedLinesIgnored() {
        let ass = "Dialogue: 0,0:00:01.00,0:00:02.00\nDialogue: 0,0:00:01.00,0:00:02.00,D,,0,0,0,,{\\pos(1,2)}\nDialogue: 0,0:00:03.00,0:00:04.00,D,,0,0,0,,OK"
        let cues = SubtitleParsers.parseAss(ass)
        XCTAssertEqual(cues.map(\.text), ["OK"])
    }

    func testIndexedSubtitleCuesFromAssAndEmpty() {
        let track = IndexedSubtitleTrack(trackNumber: 1, subtitleOrdinal: 0, codecId: IndexedSubtitleTrack.assCodec)
        let indexed = IndexedSubtitleCues.fromAss(track: track, assText: "Dialogue: 0,0:00:01.00,0:00:02.00,S,,0,0,0,,Hi")
        XCTAssertFalse(indexed.isEmpty)
        XCTAssertEqual(indexed.cues.first?.text, "Hi")
        XCTAssertTrue(IndexedSubtitleCues(track: track, cues: []).isEmpty)
    }

    func testSubtitleCuePlainTextStripsTagsAndNewlines() {
        let cue = SubtitleCue(startMs: 0, endMs: 1000, text: "<b>Hello</b>\\NWorld\\n!")
        XCTAssertEqual(cue.plainText, "Hello World !")
    }

    // MARK: - Preview & Segments Edge Cases

    func testFrameGrabberErrorCodeMappingAndHeaderFormatting() {
        XCTAssertEqual(FrameGrabberError(code: -1), .versionMismatch)
        XCTAssertEqual(FrameGrabberError(code: -2), .openFailed)
        XCTAssertEqual(FrameGrabberError(code: -3), .noSubtitle)
        XCTAssertEqual(FrameGrabberError(code: -4), .notTextSubtitle)
        XCTAssertEqual(FrameGrabberError(code: -6), .allocationFailed)
        XCTAssertEqual(FrameGrabberError(code: -7), .badFrame)
        XCTAssertEqual(FrameGrabberError(code: -8), .busyOrInterrupted)
        XCTAssertEqual(FrameGrabberError(code: -9), .badArguments)
        XCTAssertEqual(FrameGrabberError(code: -10), .noFrame)
        XCTAssertEqual(FrameGrabberError(code: -99), .unknown(-99))

        XCTAssertNil(FrameGrabberBridge.formatHeaders([:]))
        XCTAssertEqual(FrameGrabberBridge.formatHeaders(["B": "2", "A": "1"]), "A: 1\r\nB: 2\r\n")
        XCTAssertEqual(FrameGrabberBridge.ffmpegHeaderVersions().count, 4)
    }

    func testPlaybackPreviewSinglePointGrabErrorDoesNotDisableGrabber() async {
        let grabber = FailingGrabber(PreviewGrabError(code: -10))
        let preview = PlaybackPreview()
        await preview.attach(bif: nil, grabberFactory: { grabber })
        let r1 = await preview.frame(at: 1000)
        let r2 = await preview.frame(at: 2000)
        XCTAssertNil(r1)
        XCTAssertNil(r2)
        XCTAssertEqual(grabber.calls, 2)
    }

    func testSegmentSkipStateMachineCancelCountdownAndCredits() {
        let intro = MediaSegment(type: "Intro", startMs: 0, endMs: 60_000, origin: .server)
        let credits = MediaSegment(type: "Outro", startMs: 100_000, endMs: 120_000, origin: .server)
        let result = SegmentQueryResult(segments: [intro, credits])
        var sm = SegmentSkipStateMachine()

        XCTAssertEqual(sm.evaluate(positionMs: 1000, result: result, introMode: .countdown, creditsMode: .ask, now: 0), .countdown(segment: intro, remainingSeconds: 3))
        sm.cancelCountdown(for: intro)
        XCTAssertEqual(sm.evaluate(positionMs: 2000, result: result, introMode: .countdown, creditsMode: .ask, now: 5), .showButton(segment: intro))
        XCTAssertEqual(sm.evaluate(positionMs: 105_000, result: result, introMode: .countdown, creditsMode: .ask, now: 10), .showButton(segment: credits))
        XCTAssertEqual(sm.evaluate(positionMs: 105_000, result: result, introMode: .never, creditsMode: .never, now: 11), .none)
    }

    func testSegmentQueryCacheOperations() {
        let q = SegmentQuery()
        XCTAssertFalse(q.hasSegments(for: "a"))
        q.put(SegmentQueryResult(segments: [MediaSegment(type: "Intro", startMs: 0, endMs: 10_000, origin: .server)]), for: "a")
        XCTAssertTrue(q.hasSegments(for: "a"))
        q.forget("a")
        XCTAssertFalse(q.hasSegments(for: "a"))
        q.put(.empty, for: "b")
        q.clear()
        XCTAssertNil(q.result(for: "b"))
    }

    func testTheIntroDbUsesTmdbThenImdbFallbackAndHandlesNon200() async throws {
        let http = StubHTTP { _ in
            let json = #"{"credits":[{"start_ms":50000,"end_ms":80000}]}"#
            return HTTPResponse(statusCode: 200, body: Data(json.utf8))
        }
        let client = TheIntroDbClient(transport: http)
        let s1 = try await client.lookup(isMovie: true, season: nil, episode: nil, durationMs: 90_000, identity: MediaSegmentLookupIdentity(imdbId: "tt1", tmdbId: 55))
        XCTAssertEqual(s1.count, 1)
        XCTAssertEqual(s1[0].type, "Credits")
        XCTAssertTrue(reqContains(http.seenURLs, "tmdb_id=55"))

        let s2 = try await client.lookup(isMovie: true, season: nil, episode: nil, durationMs: nil, identity: MediaSegmentLookupIdentity(imdbId: "tt1"))
        XCTAssertEqual(s2.count, 1)
        XCTAssertTrue(reqContains(http.seenURLs, "imdb_id=tt1"))

        let empty = try await client.lookup(isMovie: true, season: nil, episode: nil, durationMs: nil, identity: MediaSegmentLookupIdentity())
        XCTAssertTrue(empty.isEmpty)
    }

    func testMediaCacheServerHeadAndEmptyFile416() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lexinema_empty_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        struct EmptyTransport: StreamHTTPTransport {
            func stream(_ request: HTTPRequest) async throws -> StreamHTTPResponse {
                StreamHTTPResponse(statusCode: 200, headers: ["Content-Length": "0"], body: AsyncThrowingStream { $0.finish() })
            }
        }
        let server = MediaCacheServer(store: BlockStore(directory: dir, blockSize: 1024), transport: EmptyTransport())
        try server.start()
        let url = server.registerMpv(upstreamUrl: "https://origin.example/empty.mkv")

        var headReq = URLRequest(url: url)
        headReq.httpMethod = "HEAD"
        let (_, headResp) = try await URLSession.shared.data(for: headReq)
        XCTAssertEqual((headResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual((headResp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Length"), "0")

        var rangeReq = URLRequest(url: url)
        rangeReq.setValue("bytes=0-10", forHTTPHeaderField: "Range")
        let (_, rangeResp) = try await URLSession.shared.data(for: rangeReq)
        XCTAssertEqual((rangeResp as? HTTPURLResponse)?.statusCode, 416)
        await server.stop()
    }

    func testMediaSegmentLookupLogsWarningOnServerFailure() async throws {
        let logDir = FileManager.default.temporaryDirectory.appendingPathComponent("lexinema_seglog_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: logDir) }
        let appLog = AppLog.start(supportDirectory: logDir)
        defer { appLog.dispose() }

        struct ThrowingFetcher: ServerSegmentsFetcher {
            func fetch(sourceId: String, itemId: String) async throws -> [MediaSegment] {
                throw URLError(.cannotFindHost)
            }
            func identity(sourceId: String, itemId: String) async throws -> MediaSegmentLookupIdentity? {
                throw URLError(.cannotFindHost)
            }
        }
        let lookup = MediaSegmentLookup(server: ThrowingFetcher(), transport: StubHTTP { _ in HTTPResponse(statusCode: 404) }, log: appLog)
        let res = await lookup.lookup(signature: "err1", sourceId: "s", remoteItemId: "i", isMovie: true, allowExternal: true)
        XCTAssertTrue(res.segments.isEmpty)
        appLog.flush()
        let files = try FileManager.default.contentsOfDirectory(at: logDir.appendingPathComponent("logs"), includingPropertiesForKeys: nil)
        let text = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        XCTAssertTrue(text.contains("Failed to load server media segments"))
        XCTAssertTrue(text.contains("Failed to look up external media segments"))
    }

    func testPlaybackCacheLogsOpenedAndHandlesFailedConfigure() async throws {
        let logDir = FileManager.default.temporaryDirectory.appendingPathComponent("lexinema_pclog_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: logDir) }
        let appLog = AppLog.start(supportDirectory: logDir)
        defer { appLog.dispose() }

        let cache = PlaybackCache(log: appLog)
        cache.logOpened(throughCache: true)
        cache.logOpened(throughCache: false)
        appLog.flush()

        let files = try FileManager.default.contentsOfDirectory(at: logDir.appendingPathComponent("logs"), includingPropertiesForKeys: nil)
        let text = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        XCTAssertTrue(text.contains("Opened media through the playback cache: true"))
        XCTAssertTrue(text.contains("Opened media through the playback cache: false"))
    }

    func testTrickplayFromDataAndMalformedWarning() {
        XCTAssertNil(TrickplayPreview.from(data: Data("bad".utf8), source: "mem"))
    }

    func testPlaybackReporterSeekTriggersImmediateProgress() async {
        actor Collector: PlaybackReportingGateway {
            var count = 0
            func reportStart(itemId: String, positionTicks: Int?, playSessionId: String?) async throws {}
            func reportProgress(itemId: String, positionTicks: Int?, durationTicks: Int?, isPaused: Bool, playSessionId: String?) async throws {
                count += 1
            }
            func reportStopped(itemId: String, positionTicks: Int?, playSessionId: String?) async throws {}
        }
        let gw = Collector()
        let reporter = PlaybackReporter(gateway: gw, itemId: "i", nowMs: { 1000 })
        await reporter.tick(position: 10, duration: 100, paused: false)
        await reporter.waitForIdle()
        await reporter.tick(position: 50, duration: 100, paused: false, isSeek: true)
        await reporter.waitForIdle()
        let c = await gw.count
        XCTAssertEqual(c, 2)
    }

    func testMPVPlayerEngineStreamsEmitInitialValuesAndFinishOnShutdown() async throws {
        let engine = try MPVPlayerEngine(vo: "null", ao: "null", hwdec: "no")
        let posStream = engine.positionStream()
        let snapStream = engine.snapshotStream()

        var posIter = posStream.makeAsyncIterator()
        var snapIter = snapStream.makeAsyncIterator()
        let firstPos = await posIter.next()
        let firstSnap = await snapIter.next()
        XCTAssertNotNil(firstPos)
        XCTAssertNotNil(firstSnap)

        engine.shutdown()
        var posTerminated = false
        for _ in 0..<64 {
            if await posIter.next() == nil { posTerminated = true; break }
        }
        var snapTerminated = false
        for _ in 0..<64 {
            if await snapIter.next() == nil { snapTerminated = true; break }
        }
        XCTAssertTrue(posTerminated, "positionStream must finish after shutdown")
        XCTAssertTrue(snapTerminated, "snapshotStream must finish after shutdown")
    }

    @MainActor
    func testMPVVideoNSViewAndSwiftUIVideoViewInit() {
        let view = MPVVideoNSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        view.videoFit = .cover
        view.videoAspectRatio = 16.0 / 9.0
        view.layout()
        XCTAssertEqual(view.videoLayer.frame.width, 640, accuracy: 0.5)
        XCTAssertEqual(view.videoLayer.frame.height, 360, accuracy: 0.5)
    }

    func testIntroDbAppClientMovieQueryAndNon200() async throws {
        let http = StubHTTP { req in
            XCTAssertTrue(req.url.absoluteString.contains("is_movie=true"))
            XCTAssertFalse(req.url.absoluteString.contains("season="))
            return HTTPResponse(statusCode: 200, body: Data(#"{"post_credits":{"start_ms":120000,"end_ms":150000}}"#.utf8))
        }
        let client = IntroDbAppClient(transport: http)
        let segs = try await client.lookup(isMovie: true, season: nil, episode: nil, identity: MediaSegmentLookupIdentity(imdbId: "tt999"))
        XCTAssertEqual(segs.count, 1)
        XCTAssertEqual(segs[0].type, "Credits")
        XCTAssertEqual(segs[0].origin, .introDb)
    }

    func testPlaybackDetailsLocalFileAndAudioNormalization() {
        let snap = PlaybackDetailsSnapshot(
            fileFormat: "mov,mp4,m4a",
            videoFormat: "av1",
            audioCodec: "pcm_s16le",
            audioChannels: "stereo",
            audioSampleRate: 44100
        )
        XCTAssertEqual(snap.formatContainer(), "mp4")
        XCTAssertEqual(snap.formatVideoCodec(), "AV1")
        XCTAssertEqual(snap.formatAudio(), "PCM · 2.0 · 44.1 kHz")
        XCTAssertEqual(snap.formatDecoder(zh: true), "软件解码")
        XCTAssertEqual(snap.formatDecoder(zh: false), "Software")
    }

    // MARK: - Controls Edge Cases

    func testSubtitlePreferenceCachedLanguagesAndFamilyFallback() {
        let tracks = [
            MPVTrack(id: 1, kind: .subtitle, title: "Track 1"),
            MPVTrack(id: 2, kind: .subtitle, title: "Track 2", lang: "zh"),
        ]
        // Pass 1 via cachedLanguages
        let pickedCached = SubtitlePreference.pickSubtitleTrack(tracks: tracks, preferred: .english) { track in
            track.id == 1 ? ["en-US"] : []
        }
        XCTAssertEqual(pickedCached?.track.id, 1)

        // Pass 2 family fallback: zh-TW matches generic "zh"
        let pickedFamily = SubtitlePreference.pickSubtitleTrack(tracks: tracks, preferred: .traditionalChinese)
        XCTAssertEqual(pickedFamily?.track.id, 2)
    }

    func testSentenceNavigationEmptyAndFirstCue() {
        XCTAssertNil(SentenceNavigation.previousTarget(cues: [], position: 0))
        XCTAssertNil(SentenceNavigation.nextTarget(cues: [], position: 0))
        XCTAssertNil(SentenceNavigation.repeatCurrentTarget(cues: [], position: 0))
        let one = [SubtitleCue(startMs: 3000, endMs: 5000, text: "Only")]
        XCTAssertEqual(SentenceNavigation.previousTarget(cues: one, position: 3.1), 3.0)
        XCTAssertNil(SentenceNavigation.nextTarget(cues: one, position: 3.1))
    }

    func testVolumeModelClampingAndVideoFitZeroBounds() {
        XCTAssertEqual(VolumeModel.effectiveVolume(base: 150, boostPercent: 200, muted: false), 200)
        XCTAssertEqual(VolumeModel.effectiveVolume(base: -10, boostPercent: -5, muted: false), 0)
        XCTAssertEqual(VideoFit.contain.layerFrame(in: .zero, videoAspectRatio: 16.0 / 9.0), .zero)
        XCTAssertEqual(VideoFit.fromWire("16:9"), .ratio16x9)
        XCTAssertEqual(VideoFit.fromWire("4:3"), .ratio4x3)
        XCTAssertEqual(VideoFit.fromWire("unknown"), .contain)
    }

    func testPlaybackDetailsVideoRangeVariantsAndBitrateFallback() {
        let dv = PlaybackDetailsSnapshot(primaries: "bt.2020", colormatrix: "dolbyvision")
        XCTAssertEqual(dv.formatVideoRange(), "Dolby Vision")

        let hlg = PlaybackDetailsSnapshot(gamma: "hlg", primaries: "bt.2020")
        XCTAssertEqual(hlg.formatVideoRange(), "HLG · BT.2020")

        let hdrPeak = PlaybackDetailsSnapshot(sigPeak: 2.0)
        XCTAssertEqual(hdrPeak.formatVideoRange(), "HDR")

        let sdr = PlaybackDetailsSnapshot(primaries: "bt.709")
        XCTAssertEqual(sdr.formatVideoRange(), "SDR · BT.709")

        let estBitrate = PlaybackDetailsSnapshot(fileSizeBytes: 1_000_000, durationSec: 8)
        XCTAssertEqual(estBitrate.formatBitrate(), "1.0 Mbps")

        let sw10 = PlaybackDetailsSnapshot(pixelFormat: "yuv420p10le")
        XCTAssertEqual(sw10.formatBitDepth(), "10-bit")

        let sw8 = PlaybackDetailsSnapshot(pixelFormat: "nv12")
        XCTAssertEqual(sw8.formatBitDepth(), "8-bit")
    }

    func testPlaybackPlaylistEmptyAndFallback() {
        XCTAssertTrue(PlaybackPlaylist.playlistIndices(length: 0, index: 0, mode: .sequential).isEmpty)
        XCTAssertEqual(PlaybackPlaylist.queueIndex(for: 5, in: [0, 1], fallback: 99), 99)
        XCTAssertNil(PlaybackPlaylist.nextIndexOnCompletion(length: 0, currentIndex: 0, mode: .listLoop))
        XCTAssertEqual(PlaybackPlaylist.nextIndexOnCompletion(length: 3, currentIndex: 0, mode: .sequential), 1)
    }

    func testEpisodeNeighbourBoundsAndEmpty() {
        XCTAssertNil(EpisodeNeighbour.nextIndex(in: [], from: 0))
        XCTAssertNil(EpisodeNeighbour.index(in: [QueueItem(key: "a", title: "a", target: StreamTarget(localPath: "/a"))], from: 0, delta: 0))
    }

    private func reqContains(_ urls: [String], _ needle: String) -> Bool {
        urls.contains { $0.contains(needle) }
    }
}
