import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaSources
import XCTest
@testable import LexinemaLearning

final class MockBinaryWebSocket: BinaryWebSocketTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _sentTexts: [String] = []
    private var _closed = false
    let frames: AsyncThrowingStream<BinaryWebSocketFrame, Error>
    private let continuation: AsyncThrowingStream<BinaryWebSocketFrame, Error>.Continuation

    init() {
        var captured: AsyncThrowingStream<BinaryWebSocketFrame, Error>.Continuation!
        self.frames = AsyncThrowingStream<BinaryWebSocketFrame, Error> { continuation in
            captured = continuation
        }
        self.continuation = captured
    }

    var sentTexts: [String] {
        lock.lock()
        defer { lock.unlock() }
        return _sentTexts
    }

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _closed
    }

    func enqueue(_ frame: BinaryWebSocketFrame) {
        continuation.yield(frame)
    }

    func finish() {
        continuation.finish()
    }

    func sendText(_ text: String) async throws {
        lock.withLock {
            _sentTexts.append(text)
        }
    }

    func close(code: Int, reason: String?) async {
        lock.withLock {
            _closed = true
        }
        continuation.finish()
    }
}

final class MockAudioPlayer: AudioDataPlayer, @unchecked Sendable {
    private let lock = NSLock()
    private var _played: [Data] = []
    private var _stopCount = 0
    private let shouldThrow: Bool

    init(shouldThrow: Bool = false) {
        self.shouldThrow = shouldThrow
    }

    var played: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return _played
    }

    var stopCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _stopCount
    }

    func play(data: Data) async throws {
        if shouldThrow {
            throw NSError(domain: "MockAudioPlayer", code: 1)
        }
        lock.withLock {
            _played.append(data)
        }
    }

    func stop() async {
        lock.withLock {
            _stopCount += 1
        }
    }
}

private actor Counter {
    var value = 0
    func next() -> Int {
        value += 1
        return value
    }
}

private actor ClockBox {
    var current: Date
    init(_ start: Date) { self.current = start }
    func set(_ date: Date) { self.current = date }
    func now() -> Date { current }
}

final class TranslationAndTtsTests: XCTestCase {
    private var tempDir: URL!
    private var db: LexinemaDatabase!
    private var repo: LearningCacheRepository!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_trans_tts_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        db = try LexinemaDatabase.open(tempDir.appendingPathComponent("test.sqlite").path)
        repo = LearningCacheRepository(db)
    }

    override func tearDownWithError() throws {
        db.close()
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - SubtitleTranslator

    func testTranslatorUsesGooglePrimaryAndCaches() async {
        let googleJSON = #"[[["你好","hello",null,null,10],["世界"," world",null,null,10]]]"#
        let transport = MockHTTPTransport { req in
            XCTAssertEqual(req.url.host, "translate.google.com")
            return HTTPResponse(statusCode: 200, body: Data(googleJSON.utf8))
        }
        let translator = SubtitleTranslator(repository: repo, transport: transport)

        let first = await translator.translate("hello world")
        let second = await translator.translate("  hello world  ")
        XCTAssertEqual(first, "你好世界")
        XCTAssertEqual(second, "你好世界")
        XCTAssertEqual(transport.requests.count, 1)
        let emptyTranslated = await translator.translate("   ")
        XCTAssertEqual(emptyTranslated, "")
    }

    func testTranslatorFallsBackToEdgeAndRefreshesTokenOn401() async {
        let authCount = Counter()
        let edgePostCount = Counter()

        let transport = MockHTTPTransport { req in
            if req.url.host == "translate.google.com" {
                return HTTPResponse(statusCode: 500)
            }
            if req.url.path == "/translate/auth" {
                let n = await authCount.next()
                return HTTPResponse(statusCode: 200, body: Data("token-\(n)".utf8))
            }
            if req.url.path == "/translate/translatetext" {
                let n = await edgePostCount.next()
                if n == 1 {
                    XCTAssertEqual(req.headers["Authorization"], "Bearer token-1")
                    return HTTPResponse(statusCode: 401)
                }
                XCTAssertEqual(req.headers["Authorization"], "Bearer token-2")
                let payload = #"[{"translations":null,"Translations":[{"Text":"来自Edge"}]}]"#
                return HTTPResponse(statusCode: 200, body: Data(payload.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }

        let translator = SubtitleTranslator(repository: repo, transport: transport)
        let result = await translator.translate("edge fallback")
        XCTAssertEqual(result, "来自Edge")
        let finalAuthCount = await authCount.value
        let finalEdgePostCount = await edgePostCount.value
        XCTAssertEqual(finalAuthCount, 2)
        XCTAssertEqual(finalEdgePostCount, 2)
    }

    func testTranslatorLRUTouchAndEviction() async {
        final class StepClock: @unchecked Sendable {
            private let lock = NSLock()
            var ms: Double = 1_000_000
            func next() -> Date {
                lock.lock()
                defer { ms += 1000; lock.unlock() }
                return Date(timeIntervalSince1970: ms / 1000.0)
            }
        }
        let clock = StepClock()
        let transport = MockHTTPTransport { req in
            let q = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "q" })?.value ?? ""
            let translated = "TR-\(q)"
            return HTTPResponse(statusCode: 200, body: Data(#"[[["\#(translated)","\#(q)"]]]"#.utf8))
        }
        // Each "TR-a" is 4 bytes. Cap at 8 bytes -> holds at most 2 entries.
        let translator = SubtitleTranslator(
            repository: repo,
            transport: transport,
            maxCacheBytes: 8,
            clock: { clock.next() }
        )

        _ = await translator.translate("a") // t1
        _ = await translator.translate("b") // t2
        _ = await translator.translate("a") // t3 -> touches "a", making "b" oldest!
        _ = await translator.translate("c") // t4 -> evicts "b"!

        XCTAssertEqual(repo.translation("zh-CN::a"), "TR-a")
        XCTAssertNil(repo.translation("zh-CN::b"))
        XCTAssertEqual(repo.translation("zh-CN::c"), "TR-c")
    }

    func testTranslatorCoalescesConcurrentRequests() async {
        let transport = MockHTTPTransport { _ in
            try? await Task.sleep(nanoseconds: 40_000_000)
            return HTTPResponse(statusCode: 200, body: Data(#"[[["并发","concurrent"]]]"#.utf8))
        }
        let translator = SubtitleTranslator(repository: repo, transport: transport)

        async let a = translator.translate("concurrent")
        async let b = translator.translate("concurrent")
        let (ra, rb) = await (a, b)
        XCTAssertEqual(ra, "并发")
        XCTAssertEqual(rb, "并发")
        XCTAssertEqual(transport.requests.count, 1)
    }

    // MARK: - SubtitleTranslationPrefetch

    func testPrefetchRespectsLookaheadDedupAndReset() async {
        let transport = MockHTTPTransport { req in
            let q = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "q" })?.value ?? ""
            return HTTPResponse(statusCode: 200, body: Data(#"[[["T-\#(q)","\#(q)"]]]"#.utf8))
        }
        let translator = SubtitleTranslator(repository: repo, transport: transport)
        let prefetch = SubtitleTranslationPrefetch(translator: translator, lookahead: 3, concurrency: 2)

        await prefetch.prefetch(["one", "", "two", "one", "three", "four"])
        await prefetch.waitUntilIdle()

        XCTAssertEqual(repo.translation("zh-CN::one"), "T-one")
        XCTAssertEqual(repo.translation("zh-CN::two"), "T-two")
        XCTAssertEqual(repo.translation("zh-CN::three"), "T-three")
        XCTAssertNil(repo.translation("zh-CN::four")) // beyond lookahead=3
        XCTAssertEqual(transport.requests.count, 3)

        // Repeated call deduplicates done entries.
        await prefetch.prefetch(["one", "two", "three"])
        await prefetch.waitUntilIdle()
        XCTAssertEqual(transport.requests.count, 3)

        await prefetch.reset()
    }

    // MARK: - MicrosoftTts

    func testSecMsGecDeterministicVectorAndFiveMinuteAlignment() {
        let base = Date(timeIntervalSince1970: 1_700_000_100) // 2023-11-14T22:15:00Z
        let sameBucket = Date(timeIntervalSince1970: 1_700_000_399) // 2023-11-14T22:19:59Z
        let nextBucket = Date(timeIntervalSince1970: 1_700_000_400) // 2023-11-14T22:20:00Z

        let gec1 = MicrosoftTts.secMsGec(now: base)
        let gec2 = MicrosoftTts.secMsGec(now: sameBucket)
        let gec3 = MicrosoftTts.secMsGec(now: nextBucket)

        XCTAssertEqual(gec1.count, 64)
        XCTAssertEqual(gec1, gec1.uppercased())
        XCTAssertEqual(gec1, gec2)
        XCTAssertNotEqual(gec1, gec3)
        // Exact SHA-256 vector verified independently for 1_700_000_100s (bucket 1_700_000_100s).
        XCTAssertEqual(gec1, "4F9EF42C0FA49A2DD01C1CFC9761D5A9D6D5D98252FE3C172D2C848345BD132B")

        let url = MicrosoftTts.endpointURL(now: base)
        XCTAssertEqual(url.scheme, "wss")
        XCTAssertTrue(url.absoluteString.contains("TrustedClientToken=\(MicrosoftTts.trustedClientToken)"))
        XCTAssertTrue(url.absoluteString.contains("Sec-MS-GEC=\(gec1)"))
        XCTAssertTrue(url.absoluteString.contains("Sec-MS-GEC-Version=1-\(MicrosoftTts.clientVersion)"))
    }

    func testBuildSpeechConfigAndSsmlEscaping() {
        let cfg = MicrosoftTts.buildSpeechConfigMessage(timestamp: "TS")
        XCTAssertTrue(cfg.contains("Path:speech.config"))
        XCTAssertTrue(cfg.contains("audio-24khz-48kbitrate-mono-mp3"))

        let ssml = MicrosoftTts.buildSsmlMessage(
            text: "Tom & Jerry <\"best\"> 'ever'",
            voice: MicrosoftTts.defaultEnglishVoice,
            lang: "en-US",
            requestId: "REQ1",
            timestamp: "TS"
        )
        XCTAssertTrue(ssml.contains("X-RequestId:REQ1"))
        XCTAssertTrue(ssml.contains("Path:ssml"))
        XCTAssertTrue(ssml.contains("rate='-10%'"))
        XCTAssertTrue(ssml.contains("Tom &amp; Jerry &lt;&quot;best&quot;&gt; &apos;ever&apos;"))
    }

    func testExtractAudioPayloadSupportsLengthPrefixedAndMarkerFrames() {
        let header = Data("X-RequestId:1\r\nContent-Type:audio/mpeg\r\nPath:audio\r\n".utf8)
        let mp3 = Data([0xFF, 0xFB, 0x90, 0x00, 0x01, 0x02])
        var frame = Data([UInt8((header.count >> 8) & 0xFF), UInt8(header.count & 0xFF)])
        frame.append(header)
        frame.append(mp3)
        XCTAssertEqual(MicrosoftTts.extractAudioPayload(from: frame), mp3)

        // Fallback marker-delimited framing.
        let markerFrame = Data("Content-Type:audio/mpeg\r\nPath:audio\r\n\r\n".utf8) + mp3
        XCTAssertEqual(MicrosoftTts.extractAudioPayload(from: markerFrame), mp3)
    }

    func testMicrosoftTtsSynthesizeSpeakCacheAndPlayURL() async throws {
        let connectCount = Counter()
        let audioPart1 = Data([0x49, 0x44, 0x33])
        let audioPart2 = Data([0xFF, 0xFB, 0x10])
        let player = MockAudioPlayer()
        let http = MockHTTPTransport { _ in
            HTTPResponse(statusCode: 200, body: Data([0xAA, 0xBB, 0xCC]))
        }

        let tts = MicrosoftTts(
            cacheMaxBytes: 10,
            wsFactory: { _ in
                _ = await connectCount.next()
                let ws = MockBinaryWebSocket()
                let hdr = Data("Path:audio\r\n".utf8)
                var f1 = Data([UInt8((hdr.count >> 8) & 0xFF), UInt8(hdr.count & 0xFF)])
                f1.append(hdr)
                f1.append(audioPart1)
                var f2 = Data([UInt8((hdr.count >> 8) & 0xFF), UInt8(hdr.count & 0xFF)])
                f2.append(hdr)
                f2.append(audioPart2)
                ws.enqueue(.binary(f1))
                ws.enqueue(.binary(f2))
                ws.enqueue(.text("Path:turn.end\r\n\r\n"))
                return ws
            },
            player: player,
            httpTransport: http
        )

        let bytes = try await tts.synthesize("hello")
        XCTAssertEqual(bytes, audioPart1 + audioPart2)
        let bytes1 = await tts.cacheBytes
        let count1 = await tts.cacheCount
        XCTAssertEqual(bytes1, 6)
        XCTAssertEqual(count1, 1)

        // Cache hit: no new WebSocket connection.
        try await tts.speak("hello")
        let connects1 = await connectCount.value
        XCTAssertEqual(connects1, 1)
        XCTAssertEqual(player.played.count, 1)
        XCTAssertEqual(player.stopCount, 1)

        // Second phrase (6 bytes) exceeds cacheMaxBytes=10 -> evicts first phrase.
        _ = try await tts.synthesize("world", chinese: true)
        let connects2 = await connectCount.value
        let count2 = await tts.cacheCount
        let bytes2 = await tts.cacheBytes
        XCTAssertEqual(connects2, 2)
        XCTAssertEqual(count2, 1)
        XCTAssertEqual(bytes2, 6)

        // playURL downloads via HTTPTransport and plays bytes.
        try await tts.playURL(URL(string: "https://cn.bing.com/dict/test.mp3")!)
        XCTAssertEqual(player.played.last, Data([0xAA, 0xBB, 0xCC]))

        try await tts.clearCache()
        let bytes3 = await tts.cacheBytes
        let count3 = await tts.cacheCount
        XCTAssertEqual(bytes3, 0)
        XCTAssertEqual(count3, 0)
    }

    func testMicrosoftTtsErrorPaths() async {
        let ttsConnectFail = MicrosoftTts(
            wsFactory: { _ in throw URLError(.cannotConnectToHost) },
            player: MockAudioPlayer()
        )
        do {
            _ = try await ttsConnectFail.synthesize("fail")
            XCTFail("Expected TtsError")
        } catch let error as TtsError {
            XCTAssertEqual(error.message, MicrosoftTts.failedToSynthesize)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let ttsPlayFail = MicrosoftTts(
            wsFactory: { _ in
                let ws = MockBinaryWebSocket()
                ws.enqueue(.binary(Data("\r\nPath:audio\r\n\r\n".utf8) + Data([1, 2, 3])))
                ws.enqueue(.text("Path:turn.end"))
                return ws
            },
            player: MockAudioPlayer(shouldThrow: true)
        )
        do {
            try await ttsPlayFail.speak("boom")
            XCTFail("Expected TtsError")
        } catch let error as TtsError {
            XCTAssertEqual(error.message, MicrosoftTts.failedToPlay)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testTranslatorReturnsEmptyWhenBothChannelsFail() async {
        let transport = MockHTTPTransport { _ in HTTPResponse(statusCode: 500) }
        let translator = SubtitleTranslator(repository: repo, transport: transport)
        let out = await translator.translate("unreachable")
        XCTAssertEqual(out, "")
        XCTAssertNil(repo.translation("zh-CN::unreachable"))
    }

    func testTranslatorTranslateAllPreservesOrder() async {
        let transport = MockHTTPTransport { req in
            let q = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "q" })?.value ?? ""
            return HTTPResponse(statusCode: 200, body: Data(#"[[["Z-\#(q)","\#(q)"]]]"#.utf8))
        }
        let translator = SubtitleTranslator(repository: repo, transport: transport)
        let results = await translator.translateAll(["first", "second", "third"])
        XCTAssertEqual(results, ["Z-first", "Z-second", "Z-third"])
    }

    func testPrefetchCancelClearsPendingQueue() async {
        let transport = MockHTTPTransport { _ in
            try? await Task.sleep(nanoseconds: 50_000_000)
            return HTTPResponse(statusCode: 200, body: Data(#"[[["ok","ok"]]]"#.utf8))
        }
        let translator = SubtitleTranslator(repository: repo, transport: transport)
        let prefetch = SubtitleTranslationPrefetch(translator: translator, lookahead: 5, concurrency: 1)
        await prefetch.prefetch(["a", "b", "c", "d"])
        await prefetch.cancel()
        await prefetch.waitUntilIdle()
        XCTAssertLessThan(transport.requests.count, 4)
    }

    func testMicrosoftTtsEmptyTextReturnsEmptyWithoutConnecting() async throws {
        let connects = Counter()
        let tts = MicrosoftTts(wsFactory: { _ in
            _ = await connects.next()
            return MockBinaryWebSocket()
        }, player: MockAudioPlayer())
        let data = try await tts.synthesize("   ")
        XCTAssertTrue(data.isEmpty)
        let c = await connects.value
        XCTAssertEqual(c, 0)
    }

    func testMicrosoftTtsThrowsWhenTurnEndHasNoAudio() async {
        let tts = MicrosoftTts(wsFactory: { _ in
            let ws = MockBinaryWebSocket()
            ws.enqueue(.text("Path:turn.end\r\n\r\n"))
            return ws
        }, player: MockAudioPlayer())
        do {
            _ = try await tts.synthesize("silent")
            XCTFail("Expected TtsError")
        } catch let error as TtsError {
            XCTAssertEqual(error.message, MicrosoftTts.failedToSynthesize)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testMicrosoftTtsPlayURLThrowsOnNon200() async {
        let tts = MicrosoftTts(
            player: MockAudioPlayer(),
            httpTransport: MockHTTPTransport { _ in HTTPResponse(statusCode: 404) }
        )
        do {
            try await tts.playURL(URL(string: "https://cn.bing.com/missing.mp3")!)
            XCTFail("Expected TtsError")
        } catch let error as TtsError {
            XCTAssertEqual(error.message, MicrosoftTts.failedToPlay)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testMicrosoftTtsTimesOutAndClosesHangingSocket() async {
        final class SocketBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _ws: MockBinaryWebSocket?
            var ws: MockBinaryWebSocket? {
                get { lock.withLock { _ws } }
                set { lock.withLock { _ws = newValue } }
            }
        }
        let box = SocketBox()
        let tts = MicrosoftTts(
            timeout: 0.15,
            wsFactory: { _ in
                let ws = MockBinaryWebSocket()
                box.ws = ws
                return ws // Never sends Path:turn.end.
            },
            player: MockAudioPlayer()
        )

        let started = Date()
        do {
            _ = try await tts.synthesize("hang forever")
            XCTFail("Expected timeout TtsError")
        } catch let error as TtsError {
            XCTAssertEqual(error.message, MicrosoftTts.failedToSynthesize)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(elapsed, 2.0, "Timeout should fire promptly near 0.15s")
        XCTAssertTrue(box.ws?.isClosed == true, "Hanging socket must be closed on timeout")
    }

    func testMicrosoftTtsCancellationWakesAndClosesHangingSocket() async {
        final class SocketBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _ws: MockBinaryWebSocket?
            var ws: MockBinaryWebSocket? {
                get { lock.withLock { _ws } }
                set { lock.withLock { _ws = newValue } }
            }
        }
        let box = SocketBox()
        let connected = expectation(description: "WebSocket connected")
        let tts = MicrosoftTts(
            timeout: 10.0,
            wsFactory: { _ in
                let ws = MockBinaryWebSocket()
                box.ws = ws
                connected.fulfill()
                return ws // Never sends Path:turn.end.
            },
            player: MockAudioPlayer()
        )

        let started = Date()
        let task = Task {
            try await tts.synthesize("cancel me")
        }
        await fulfillment(of: [connected], timeout: 2.0)
        task.cancel()

        let result = await task.result
        switch result {
        case .success:
            XCTFail("Expected cancelled synthesis to throw")
        case .failure:
            break
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(elapsed, 2.0, "Cancellation must wake up immediately without waiting for 10s timeout")
        XCTAssertTrue(box.ws?.isClosed == true, "Hanging socket must be closed on cancellation")
    }
}
