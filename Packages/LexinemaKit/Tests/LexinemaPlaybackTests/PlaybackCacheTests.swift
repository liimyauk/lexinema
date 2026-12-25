import Foundation
import LexinemaCore
import LexinemaSources
import XCTest
@testable import LexinemaPlayback

/// Thread-safe mock streaming transport for `MediaCacheServer` tests.
private final class MockStreamTransport: StreamHTTPTransport, @unchecked Sendable {
    let payload: Data
    private let lock = NSLock()
    var redirectTarget: URL?
    var redirectCount = 0
    var requestCount = 0
    var capturedHeaders: [[String: String]] = []
    var capturedURLs: [URL] = []
    var chunkSize: Int
    var chunkDelayNs: UInt64
    var activeStreams = 0
    var maxActiveStreams = 0
    var expireOnceWith403 = false

    init(payload: Data, chunkSize: Int = 1024, chunkDelayNs: UInt64 = 0) {
        self.payload = payload
        self.chunkSize = chunkSize
        self.chunkDelayNs = chunkDelayNs
    }

    func stream(_ request: HTTPRequest) async throws -> StreamHTTPResponse {
        let (shouldRedirect, redirectURL, should403) = lock.withLock { () -> (Bool, URL?, Bool) in
            requestCount += 1
            capturedHeaders.append(request.headers)
            capturedURLs.append(request.url)
            if let redirect = redirectTarget, request.url.host != redirect.host {
                redirectCount += 1
                return (true, redirect, false)
            }
            if expireOnceWith403, let redirect = redirectTarget, request.url.host == redirect.host {
                expireOnceWith403 = false
                return (false, nil, true)
            }
            return (false, nil, false)
        }

        if shouldRedirect, let redirectURL {
            let empty = AsyncThrowingStream<Data, Error> { $0.finish() }
            return StreamHTTPResponse(statusCode: 307, headers: ["Location": redirectURL.absoluteString], body: empty)
        }
        if should403 {
            let empty = AsyncThrowingStream<Data, Error> { $0.finish() }
            return StreamHTTPResponse(statusCode: 403, headers: [:], body: empty)
        }

        let total = payload.count
        let rangeHeader = request.headers.first { $0.key.lowercased() == "range" }?.value
        let range = ByteRange.parse(rangeHeader)
        let resolved = range?.resolve(total: total)
        let start = resolved?.start ?? 0
        let end = resolved?.end ?? (total - 1)
        let slice = payload.subdata(in: start..<(end + 1))

        let cSize = max(1, chunkSize)
        let delay = chunkDelayNs
        let status = range != nil ? 206 : 200
        var headers = ["Content-Length": "\(slice.count)", "Accept-Ranges": "bytes"]
        if range != nil {
            headers["Content-Range"] = ByteRange.contentRange(start: start, end: end, total: total)
        }

        let body = AsyncThrowingStream<Data, Error> { continuation in
            let task = Task {
                self.lock.withLock {
                    self.activeStreams += 1
                    if self.activeStreams > self.maxActiveStreams {
                        self.maxActiveStreams = self.activeStreams
                    }
                }
                defer {
                    self.lock.withLock { self.activeStreams -= 1 }
                }
                var offset = 0
                while offset < slice.count {
                    if Task.isCancelled { break }
                    let take = min(cSize, slice.count - offset)
                    let chunk = slice.subdata(in: offset..<(offset + take))
                    continuation.yield(chunk)
                    offset += take
                    if delay > 0 && offset < slice.count {
                        try? await Task.sleep(nanoseconds: delay)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }

        return StreamHTTPResponse(statusCode: status, headers: headers, body: body)
    }
}

final class PlaybackCacheTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_cache_\(label)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePatternData(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            bytes[i] = UInt8(i & 0xFF)
        }
        return Data(bytes)
    }

    // MARK: - ByteRange

    func testByteRangeParsingAndBlockSplitting() {
        XCTAssertEqual(ByteRange.parse("bytes=0-1023"), ByteRange(start: 0, end: 1023))
        XCTAssertEqual(ByteRange.parse("bytes=512-"), ByteRange(start: 512))
        XCTAssertEqual(ByteRange.parse("bytes=-256"), ByteRange(suffixLength: 256))
        XCTAssertNil(ByteRange.parse("bytes=0-10,20-30"))
        XCTAssertNil(ByteRange.parse("items=0-5"))
        XCTAssertNil(ByteRange.parse("bytes=10-5"))
        XCTAssertNil(ByteRange.parse(nil))

        let resolved1 = ByteRange.parse("bytes=100-")?.resolve(total: 1000)
        XCTAssertEqual(resolved1?.start, 100)
        XCTAssertEqual(resolved1?.end, 999)

        let resolvedSuffix = ByteRange.parse("bytes=-200")?.resolve(total: 1000)
        XCTAssertEqual(resolvedSuffix?.start, 800)
        XCTAssertEqual(resolvedSuffix?.end, 999)

        XCTAssertEqual(ByteRange.parseContentRangeTotal("bytes 0-0/4096"), 4096)
        XCTAssertEqual(ByteRange.parseContentRangeTotal("bytes */100"), 100)
        XCTAssertNil(ByteRange.parseContentRangeTotal("bytes 0-1/*"))

        let slices = blocksFor(start: 10, end: 25, blockSize: 16)
        XCTAssertEqual(slices, [
            BlockSlice(index: 0, from: 10, to: 15),
            BlockSlice(index: 1, from: 0, to: 9),
        ])
    }

    // MARK: - BlockStore

    func testBlockStoreAtomicWriteReadAndLRUEviction() async throws {
        let dir = try makeTempDir("store")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = BlockStore(directory: dir, blockSize: 16)
        let data0 = Data(repeating: 0xAA, count: 16)
        let data1 = Data(repeating: 0xBB, count: 16)
        await store.write(token: "old", index: 0, data: data0)
        try await Task.sleep(nanoseconds: 50_000_000)
        await store.write(token: "new", index: 0, data: data1)

        // Ensure no lingering .tmp files.
        let contents = try FileManager.default.contentsOfDirectory(at: store.entryDir(for: "old"), includingPropertiesForKeys: nil)
        XCTAssertEqual(contents.map(\.lastPathComponent), ["000000.blk"])

        let readBack = await store.read(token: "old", index: 0)
        XCTAssertEqual(readBack, data0)
        let count = await store.blockCount()
        XCTAssertEqual(count, 2)
        let bytes = await store.totalBytes()
        XCTAssertEqual(bytes, 32)

        await store.writeLength(token: "new", totalLength: 12345)
        let storedLen = await store.readLength(token: "new")
        XCTAssertEqual(storedLen, 12345)

        let entries = await store.entriesByAge()
        XCTAssertEqual(entries.map(\.token), ["old", "new"])

        let removed = await store.trimTo(maxBytes: 25)
        XCTAssertEqual(removed, 1)
        let oldAfter = await store.read(token: "old", index: 0)
        XCTAssertNil(oldAfter)
        let newAfter = await store.read(token: "new", index: 0)
        XCTAssertEqual(newAfter, data1)
    }

    func testBlockStoreTrimReportsDeleteFailuresAndContinues() async throws {
        let dir = try makeTempDir("trim_fail")
        defer { try? FileManager.default.removeItem(at: dir) }

        struct FakeDeleteError: Error {}
        let failedTokens = TokenCollector()
        let store = BlockStore(directory: dir, blockSize: 8) { url in
            if url.lastPathComponent == "locked" {
                throw FakeDeleteError()
            }
            try FileManager.default.removeItem(at: url)
        }
        await store.write(token: "locked", index: 0, data: Data(repeating: 1, count: 8))
        try await Task.sleep(nanoseconds: 50_000_000)
        await store.write(token: "removable", index: 0, data: Data(repeating: 2, count: 8))

        let removed = await store.trimTo(maxBytes: 0) { token, _ in
            failedTokens.append(token)
        }
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(failedTokens.values, ["locked"])
    }

    // MARK: - MediaCacheServer

    func testMediaCacheServerRange206AndMediaRoute() async throws {
        let dir = try makeTempDir("server_range")
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = makePatternData(count: 10_000)
        let mock = MockStreamTransport(payload: payload, chunkSize: 1024)
        let store = BlockStore(directory: dir, blockSize: 4096)
        let server = MediaCacheServer(store: store, transport: mock, prefetchBlocks: 2, maxConcurrentFills: 4)
        try server.start()
        defer {
            Task { await server.stop() }
        }

        let mpvURL = server.registerMpv(upstreamUrl: "https://origin.example/video.mkv")
        let mediaURL = server.registerMedia(upstreamUrl: "https://origin.example/video.mkv")

        var rangeReq = URLRequest(url: mpvURL)
        rangeReq.setValue("bytes=100-599", forHTTPHeaderField: "Range")
        let (rangeData, rangeResp) = try await URLSession.shared.data(for: rangeReq)
        let httpRange = try XCTUnwrap(rangeResp as? HTTPURLResponse)
        XCTAssertEqual(httpRange.statusCode, 206)
        XCTAssertEqual(httpRange.value(forHTTPHeaderField: "Content-Range"), "bytes 100-599/10000")
        XCTAssertEqual(rangeData, payload.subdata(in: 100..<600))

        // Full fetch via /lexinema_media_cache/<token>
        let (fullData, fullResp) = try await URLSession.shared.data(from: mediaURL)
        XCTAssertEqual((fullResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(fullData, payload)

        // Unknown token returns 404.
        let (_, badResp) = try await URLSession.shared.data(from: URL(string: "\(server.origin)/lexinema_mpv_cache/missing")!)
        XCTAssertEqual((badResp as? HTTPURLResponse)?.statusCode, 404)

        await server.stop()
    }

    func testMediaCacheServerStreamsSmallRangeBeforeFullBlockCompletes() async throws {
        let dir = try makeTempDir("streaming")
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = makePatternData(count: 16_384)
        // Slow upstream: 16 KiB block in 256B chunks with 25ms delay (~1.6s full block).
        let mock = MockStreamTransport(payload: payload, chunkSize: 256, chunkDelayNs: 25_000_000)
        let store = BlockStore(directory: dir, blockSize: 16_384)
        let server = MediaCacheServer(store: store, transport: mock, prefetchBlocks: 0, maxConcurrentFills: 2)
        try server.start()

        let url = server.registerMpv(upstreamUrl: "https://origin.example/slow.mkv")
        let start = Date()
        var req = URLRequest(url: url)
        req.setValue("bytes=0-127", forHTTPHeaderField: "Range")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(data, payload.subdata(in: 0..<128))
        // Must return well before full 1.6s block completes.
        XCTAssertLessThan(elapsed, 0.9, "Small Range waited too long: \(elapsed)s")
        await server.stop()
    }

    func testMediaCacheServerCaches307RedirectAndStripsSensitiveHeaders() async throws {
        let dir = try makeTempDir("redirect")
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = makePatternData(count: 8_192)
        let mock = MockStreamTransport(payload: payload, chunkSize: 2048)
        mock.redirectTarget = URL(string: "https://cdn.other.example/signed.mkv?X-Amz-Expires=3600")!
        let store = BlockStore(directory: dir, blockSize: 4096)
        let server = MediaCacheServer(store: store, transport: mock, prefetchBlocks: 0, maxConcurrentFills: 4)
        try server.start()

        let url = server.registerMpv(
            upstreamUrl: "https://emby.example/Videos/1/stream",
            headers: ["X-Emby-Token": "SECRET", "User-Agent": "Lexinema/1.0.0"]
        )
        let (data, resp) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data, payload)
        // Redirect should only have been resolved once across length probe + 2 blocks.
        XCTAssertEqual(mock.redirectCount, 1)
        // Cross-origin CDN requests must not leak X-Emby-Token.
        let cdnHeaders = zip(mock.capturedURLs, mock.capturedHeaders)
            .filter { $0.0.host == "cdn.other.example" }
            .map(\.1)
        XCTAssertFalse(cdnHeaders.isEmpty)
        for hdrs in cdnHeaders {
            XCTAssertNil(hdrs["X-Emby-Token"])
            XCTAssertEqual(hdrs["User-Agent"], "Lexinema/1.0.0")
        }

        await server.stop()
    }

    func testMediaCacheServerWarmPersistsLengthAndRespectsConcurrencyCap() async throws {
        let dir = try makeTempDir("warm")
        defer { try? FileManager.default.removeItem(at: dir) }

        let blockSize = 1024
        let payload = makePatternData(count: blockSize * 12)
        let mock = MockStreamTransport(payload: payload, chunkSize: 256, chunkDelayNs: 10_000_000)
        let store = BlockStore(directory: dir, blockSize: blockSize)
        let server = MediaCacheServer(store: store, transport: mock, prefetchBlocks: 8, maxConcurrentFills: 3)
        try server.start()

        let upstream = "https://origin.example/movie.mkv"
        await server.warm(upstreamUrl: upstream)
        let token = MediaCacheServer.cacheToken(upstreamUrl: upstream)
        let savedLen = await store.readLength(token: token)
        XCTAssertEqual(savedLen, payload.count)

        // Wait for background warmup fills for block 0 and tail block (11) to persist before stopping.
        var block0: Data?
        var blockTail: Data?
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline && (block0 == nil || blockTail == nil) {
            block0 = await store.read(token: token, index: 0)
            blockTail = await store.read(token: token, index: 11)
            if block0 == nil || blockTail == nil {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }

        await server.stop()
        XCTAssertLessThanOrEqual(server.maxObservedActiveFills, 3)
        XCTAssertLessThanOrEqual(mock.maxActiveStreams, 3)
        // Tail block (index 11) and first block (index 0) should have persisted.
        XCTAssertNotNil(block0)
        XCTAssertNotNil(blockTail)
    }

    // MARK: - PlaybackCache Facade

    func testPlaybackCacheFacadeLifecycleAndPolicy() async throws {
        let support = try makeTempDir("facade")
        defer { try? FileManager.default.removeItem(at: support) }

        let payload = makePatternData(count: 2048)
        let mock = MockStreamTransport(payload: payload, chunkSize: 1024)
        let store = BlockStore(directory: support.appendingPathComponent("playbackCache"), blockSize: 1024)
        let server = MediaCacheServer(store: store, transport: mock)
        let cache = PlaybackCache(store: store, server: server)

        let ok = await cache.configure(supportDir: support)
        XCTAssertTrue(ok)
        XCTAssertTrue(cache.isRunning)

        // Default followLearning with learningMode=false -> bypass cache.
        let bypassed = cache.openMpv(StreamTarget(url: "https://example.com/a.mkv"))
        XCTAssertFalse(bypassed.throughCache)

        // Local file -> always bypass.
        cache.policy = MpvCachePolicy(mode: .always, learningMode: true)
        let local = cache.openMpv(StreamTarget(localPath: "/tmp/a.mkv"))
        XCTAssertFalse(local.throughCache)

        // Remote + always -> routes through /lexinema_mpv_cache/.
        let proxied = cache.openMpv(StreamTarget(url: "https://example.com/a.mkv"))
        XCTAssertTrue(proxied.throughCache)
        XCTAssertTrue(proxied.url.contains(PlaybackCache.mpvRoute))
        await cache.warmupReady

        let fetched = await cache.fetchThroughCache("https://example.com/a.mkv")
        XCTAssertEqual(fetched, payload)

        await cache.stop()
        await cache.clear()
        let countAfterClear = await cache.blockCount()
        XCTAssertEqual(countAfterClear, 0)
    }
}

private final class TokenCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
    func append(_ token: String) {
        lock.lock()
        storage.append(token)
        lock.unlock()
    }
}
