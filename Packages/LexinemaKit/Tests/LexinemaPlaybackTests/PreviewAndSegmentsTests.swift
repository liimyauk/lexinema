import CoreGraphics
import Foundation
import LexinemaCore
import LexinemaSources
import XCTest
@testable import LexinemaPlayback

private enum BifBuilder {
    static func build(timescale: UInt32 = 1000, intervalMs: UInt32 = 10_000, frames: [(UInt32, Data)]) -> Data {
        var header = Data(repeating: 0, count: 64)
        header[0] = 0x42; header[1] = 0x49; header[2] = 0x46; header[3] = 0xFF
        writeU32LE(&header, at: 4, 1) // version
        writeU32LE(&header, at: 8, UInt32(frames.count))
        writeU32LE(&header, at: 12, timescale)
        writeU32LE(&header, at: 16, intervalMs)

        let tableSize = (frames.count + 1) * 12
        var offset = UInt64(64 + tableSize)
        var table = Data()
        var payloads = Data()
        for (ts, jpeg) in frames {
            var entry = Data(count: 12)
            writeU32LE(&entry, at: 0, ts)
            writeU64LE(&entry, at: 4, offset)
            table.append(entry)
            payloads.append(jpeg)
            offset += UInt64(jpeg.count)
        }
        var terminator = Data(count: 12)
        writeU32LE(&terminator, at: 0, 0xFFFF_FFFF)
        writeU64LE(&terminator, at: 4, offset)
        table.append(terminator)
        return header + table + payloads
    }

    private static func writeU32LE(_ data: inout Data, at offset: Int, _ val: UInt32) {
        data[offset] = UInt8(val & 0xFF)
        data[offset + 1] = UInt8((val >> 8) & 0xFF)
        data[offset + 2] = UInt8((val >> 16) & 0xFF)
        data[offset + 3] = UInt8((val >> 24) & 0xFF)
    }

    private static func writeU64LE(_ data: inout Data, at offset: Int, _ val: UInt64) {
        writeU32LE(&data, at: offset, UInt32(val & 0xFFFF_FFFF))
        writeU32LE(&data, at: offset + 4, UInt32(val >> 32))
    }
}

private final class MockGrabber: SeekPreviewSource, @unchecked Sendable {
    private let delayNs: UInt64
    private let failError: Error?
    private let lock = NSLock()
    var disposed = false

    init(delayNs: UInt64 = 0, failError: Error? = nil) {
        self.delayNs = delayNs
        self.failError = failError
    }

    func grab(timestampMs: Int, targetWidth: Int, timeoutMs: Int) async throws -> ExtractedFrame? {
        if delayNs > 0 {
            try? await Task.sleep(nanoseconds: delayNs)
        }
        if let failError { throw failError }
        let rgba = Data(repeating: 255, count: 4 * 2 * 4)
        return ExtractedFrame(timestampMs: timestampMs, width: 4, height: 2, rgba: rgba)
    }

    func dispose() {
        lock.lock()
        disposed = true
        lock.unlock()
    }
}

private actor MockServerFetcher: ServerSegmentsFetcher {
    var segments: [MediaSegment]
    var identityResult: MediaSegmentLookupIdentity?
    var shouldThrow = false
    var fetchCount = 0
    var delayNs: UInt64 = 0

    init(segments: [MediaSegment] = [], identity: MediaSegmentLookupIdentity? = nil) {
        self.segments = segments
        self.identityResult = identity
    }

    func setThrow(_ value: Bool) { shouldThrow = value }
    func setDelay(_ ns: UInt64) { delayNs = ns }

    func fetch(sourceId: String, itemId: String) async throws -> [MediaSegment] {
        fetchCount += 1
        if delayNs > 0 { try? await Task.sleep(nanoseconds: delayNs) }
        if shouldThrow { throw URLError(.badServerResponse) }
        return segments
    }

    func identity(sourceId: String, itemId: String) async throws -> MediaSegmentLookupIdentity? {
        identityResult
    }
}

private final class MockSegmentHTTP: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    var capturedRequests: [HTTPRequest] = []
    var handler: @Sendable (HTTPRequest) throws -> HTTPResponse

    init(handler: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock {
            capturedRequests.append(request)
        }
        return try handler(request)
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

final class PreviewAndSegmentsTests: XCTestCase {
    // MARK: - BIF & Trickplay

    func testBifParseAndNearestLookup() throws {
        let f0 = Data([0xFF, 0xD8, 0x00, 0x01])
        let f1 = Data([0xFF, 0xD8, 0x00, 0x02, 0x03])
        let f2 = Data([0xFF, 0xD8, 0x00, 0x04])
        let data = BifBuilder.build(timescale: 1000, intervalMs: 5000, frames: [
            (0, f0),
            (5000, f1),
            (10000, f2),
        ])
        let bif = try BifFile.parse(data)
        XCTAssertEqual(bif.version, 1)
        XCTAssertEqual(bif.timescale, 1000)
        XCTAssertEqual(bif.intervalMs, 5000)
        XCTAssertEqual(bif.entries.count, 3)

        XCTAssertEqual(bif.nearest(at: -5)?.jpeg, f0)
        XCTAssertEqual(bif.nearest(at: 0)?.jpeg, f0)
        XCTAssertEqual(bif.nearest(at: 4999)?.jpeg, f0)
        XCTAssertEqual(bif.nearest(at: 5000)?.jpeg, f1)
        XCTAssertEqual(bif.nearest(at: 9999)?.jpeg, f1)
        XCTAssertEqual(bif.nearest(at: 99_999)?.jpeg, f2)

        XCTAssertThrowsError(try BifFile.parse(Data(repeating: 0, count: 16)))
        XCTAssertThrowsError(try BifFile.parse(Data(repeating: 0, count: 80)))
    }

    func testTrickplayDiscoveryAndMalformedWarning() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_bif_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Trickplay"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let moviePath = dir.appendingPathComponent("movie.mkv").path
        let bifBytes = BifBuilder.build(frames: [(0, Data([0xFF, 0xD8, 0xFF, 0xD9]))])

        // Trickplay/index.bif fallback
        let trickplayPath = dir.appendingPathComponent("Trickplay/index.bif")
        try bifBytes.write(to: trickplayPath)
        let found1 = TrickplayPreview.find(mediaPath: moviePath)
        XCTAssertEqual(found1?.source, trickplayPath.path)

        // <stem>.bif takes priority
        let stemBif = dir.appendingPathComponent("movie.bif")
        try bifBytes.write(to: stemBif)
        let found2 = TrickplayPreview.find(mediaPath: moviePath)
        XCTAssertEqual(found2?.source, stemBif.path)

        // Malformed BIF logs contract warning
        let logDir = dir.appendingPathComponent("logs_root")
        let appLog = AppLog.start(supportDirectory: logDir)
        defer { appLog.dispose() }
        try Data(repeating: 0x11, count: 80).write(to: stemBif)
        try Data(repeating: 0x11, count: 80).write(to: trickplayPath)
        XCTAssertNil(TrickplayPreview.find(mediaPath: moviePath, log: appLog))
        appLog.flush()
        let logFiles = try FileManager.default.contentsOfDirectory(at: logDir.appendingPathComponent("logs"), includingPropertiesForKeys: nil)
        let logText = try logFiles.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        XCTAssertTrue(logText.contains(malformedBifMessage))
    }

    // MARK: - RawFrameDecoder

    func testRawFrameDecoderValidAndErrors() throws {
        let rgba = Data(repeating: 128, count: 8 * 4 * 4)
        let image = try RawFrameDecoder.decodeRGBA(rgba, width: 8, height: 4)
        XCTAssertEqual(image.width, 8)
        XCTAssertEqual(image.height, 4)

        XCTAssertThrowsError(try RawFrameDecoder.decodeRGBA(rgba, width: 0, height: 4))
        XCTAssertThrowsError(try RawFrameDecoder.decodeRGBA(Data(count: 10), width: 4, height: 4))
    }

    // MARK: - PlaybackPreview

    func testPlaybackPreviewBifPriorityFallbackAndLatestWins() async throws {
        let preview = PlaybackPreview(targetWidth: 160)
        let bifData = BifBuilder.build(frames: [(0, Data([1, 2, 3])), (5000, Data([4, 5, 6]))])
        let bif = try BifFile.parse(bifData)

        let slowGrabber = MockGrabber(delayNs: 80_000_000)
        await preview.attach(bif: bif, grabberFactory: { slowGrabber })
        if case .jpeg(let ts, let data) = await preview.frame(at: 5200) {
            XCTAssertEqual(ts, 5000)
            XCTAssertEqual(data, Data([4, 5, 6]))
        } else {
            XCTFail("Expected JPEG thumbnail from BIF")
        }

        // Fallback to grabber with latest-wins cancellation
        await preview.attach(bif: nil, grabberFactory: { slowGrabber })
        async let first = preview.frame(at: 1000)
        try? await Task.sleep(nanoseconds: 10_000_000)
        async let second = preview.frame(at: 2000)
        let r1 = await first
        let r2 = await second
        XCTAssertNil(r1, "Stale hover request should be discarded")
        if case .image(let ts, let img) = r2 {
            XCTAssertEqual(ts, 2000)
            XCTAssertEqual(img.width, 4)
            XCTAssertEqual(img.height, 2)
        } else {
            XCTFail("Expected decoded CGImage from latest hover request")
        }

        await preview.dispose()
        XCTAssertTrue(slowGrabber.disposed)
    }

    func testFfmpegPreviewFrameGrabberRealSyntheticMP4() async throws {
        let mp4URL = try PlaybackTestMedia.makeTinyMP4(durationSeconds: 1.0)
        defer { try? FileManager.default.removeItem(at: mp4URL.deletingLastPathComponent()) }

        let grabber = try await FfmpegPreviewFrameGrabber.open(path: mp4URL.path, timeoutMs: 5000)
        defer { grabber.dispose() }
        XCTAssertEqual(grabber.info.videoWidth, 320)
        XCTAssertEqual(grabber.info.videoHeight, 240)
        XCTAssertGreaterThan(grabber.info.durationMs, 500)

        let maybeFrame = try await grabber.grab(timestampMs: 250, targetWidth: 160)
        let frame = try XCTUnwrap(maybeFrame)
        XCTAssertEqual(frame.width, 160)
        XCTAssertEqual(frame.height, 120)
        let img = try RawFrameDecoder.decodeRGBA(frame.rgba, width: frame.width, height: frame.height)
        XCTAssertEqual(img.width, 160)
        XCTAssertEqual(img.height, 120)
    }

    // MARK: - SegmentSkipStateMachine

    func testSegmentSkipStateMachineCountdownAndSeekBackSuppression() {
        let intro = MediaSegment(type: "Intro", startMs: 10_000, endMs: 90_000, origin: .server)
        let result = SegmentQueryResult(segments: [intro])
        var sm = SegmentSkipStateMachine(countdownDurationSeconds: 3)

        XCTAssertEqual(sm.evaluate(positionMs: 5_000, result: result, introMode: .countdown, creditsMode: .never, now: 0), .none)
        XCTAssertEqual(sm.evaluate(positionMs: 12_000, result: result, introMode: .countdown, creditsMode: .never, now: 10), .countdown(segment: intro, remainingSeconds: 3))
        XCTAssertEqual(sm.evaluate(positionMs: 13_000, result: result, introMode: .countdown, creditsMode: .never, now: 11), .countdown(segment: intro, remainingSeconds: 2))
        XCTAssertEqual(sm.evaluate(positionMs: 15_000, result: result, introMode: .countdown, creditsMode: .never, now: 13), .skipNow(segment: intro))

        // Seek back from main feature (120s) into intro (20s) -> must NOT auto-skip, show button only.
        var autoSM = SegmentSkipStateMachine()
        XCTAssertEqual(autoSM.evaluate(positionMs: 120_000, result: result, introMode: .auto, creditsMode: .never, now: 0), .none)
        XCTAssertEqual(autoSM.evaluate(positionMs: 20_000, result: result, introMode: .auto, creditsMode: .never, now: 1), .showButton(segment: intro))
    }

    func testSegmentMergeAndSort() {
        let s1 = MediaSegment(type: "Intro", startMs: 10_000, endMs: 40_000, origin: .server)
        let s2 = MediaSegment(type: "Intro", startMs: 35_000, endMs: 60_000, origin: .server)
        let s3 = MediaSegment(type: "Credits", startMs: 900_000, endMs: 960_000, origin: .server)
        let res = SegmentQueryResult(segments: [s3, s2, s1])
        XCTAssertEqual(res.segments.count, 2)
        XCTAssertEqual(res.segments[0].startMs, 10_000)
        XCTAssertEqual(res.segments[0].endMs, 60_000)
        XCTAssertEqual(res.next(after: 70_000), s3)
    }

    // MARK: - External Clients & MediaSegmentLookup

    func testTheIntroDbPriorityAndIntroDbFallback() async throws {
        let http = MockSegmentHTTP { req in
            let url = req.url.absoluteString
            if url.contains("theintrodb.org") {
                XCTAssertTrue(url.contains("tvdb_id=42"))
                XCTAssertEqual(req.headers["Authorization"], "Bearer my-key")
                return HTTPResponse(statusCode: 404)
            }
            if url.contains("introdb.app") {
                let json = #"{"intro":{"start_ms":15000,"end_ms":85000}}"#
                return HTTPResponse(statusCode: 200, body: Data(json.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }

        let server = MockServerFetcher(
            segments: [],
            identity: MediaSegmentLookupIdentity(imdbId: "tt12345", tmdbId: 99, tvdbId: 42, durationMs: 2_400_000)
        )
        let lookup = MediaSegmentLookup(server: server, transport: http, theIntroDbApiKey: "my-key")

        let r1 = await lookup.lookup(
            signature: "ep1",
            sourceId: "s1",
            remoteItemId: "i1",
            isMovie: false,
            season: 1,
            episode: 2,
            allowExternal: true
        )
        XCTAssertTrue(r1.externalLookedUp)
        XCTAssertEqual(r1.segments.count, 1)
        XCTAssertEqual(r1.segments[0].origin, .introDb)
        XCTAssertEqual(r1.segments[0].startMs, 15_000)
    }

    func testMediaSegmentLookupCoalescesConcurrentRequestsAndSkipsExternalWhenServerHits() async throws {
        let http = MockSegmentHTTP { _ in
            XCTFail("External lookup should not be called when server already has skippable segment")
            return HTTPResponse(statusCode: 500)
        }
        let server = MockServerFetcher(
            segments: [MediaSegment(type: "Intro", startMs: 5000, endMs: 45000, origin: .server)]
        )
        await server.setDelay(30_000_000)

        let lookup = MediaSegmentLookup(server: server, transport: http)
        async let a = lookup.lookup(signature: "same", sourceId: "s", remoteItemId: "1", isMovie: true, allowExternal: true)
        async let b = lookup.lookup(signature: "same", sourceId: "s", remoteItemId: "1", isMovie: true, allowExternal: true)
        let (ra, rb) = await (a, b)
        XCTAssertEqual(ra, rb)
        XCTAssertFalse(ra.externalLookedUp)
        let calls = await server.fetchCount
        XCTAssertEqual(calls, 1)
    }
}
