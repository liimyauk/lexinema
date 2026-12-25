import Foundation
import LexinemaCore
import LexinemaSources
import XCTest
@testable import LexinemaDanmaku

private final class DanmakuMockHTTP: HTTPTransport, @unchecked Sendable {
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

final class DanmakuTests: XCTestCase {
    private var tempDir: URL!
    private var log: AppLog!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_danmaku_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        log = AppLog.start(supportDirectory: tempDir)
    }

    override func tearDownWithError() throws {
        log.dispose()
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func readLogText() -> String {
        let dir = tempDir.appendingPathComponent("logs")
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return ""
        }
        return files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    }

    // MARK: - DanmakuComment

    func testCommentClassificationAndFromDandanplay() {
        let scroll = DanmakuComment.fromDandanplay(p: "12.5,1,16777215,user", text: "hi")
        XCTAssertEqual(scroll.timeMs, 12_500)
        XCTAssertTrue(scroll.isScroll)
        XCTAssertFalse(scroll.isColored)

        let reverse = DanmakuComment(timeMs: 0, mode: 6, color: 0, text: "rev")
        XCTAssertTrue(reverse.isScroll)
        XCTAssertTrue(reverse.isReverse)
        XCTAssertFalse(reverse.isColored)

        let bottom = DanmakuComment(timeMs: 0, mode: 4, color: 0xFF0000, text: "bot")
        XCTAssertTrue(bottom.isBottom)
        XCTAssertTrue(bottom.isColored)

        let top = DanmakuComment(timeMs: 0, mode: 5, color: 0, text: "top")
        XCTAssertTrue(top.isTop)

        let fixed7 = DanmakuComment(timeMs: 0, mode: 7, color: 0, text: "f7")
        let fixed8 = DanmakuComment(timeMs: 0, mode: 8, color: 0, text: "f8")
        XCTAssertTrue(fixed7.isFixed)
        XCTAssertTrue(fixed8.isFixed)

        let match = DanmakuMatch(episodeId: 101, animeTitle: "Frieren", episodeTitle: "Ep 1")
        XCTAssertEqual(match.label, "Frieren · Ep 1")
        XCTAssertEqual(DanmakuMatch(episodeId: 1, animeTitle: "Solo", episodeTitle: "").label, "Solo")
        XCTAssertEqual(DanmakuMatch(episodeId: 1, animeTitle: "", episodeTitle: "Ep 2").label, "Ep 2")
    }

    // MARK: - DandanplayClient

    func testDandanplayClientCustomApiBaseMatchAndSortedComments() async throws {
        let transport = DanmakuMockHTTP { req in
            if req.url.path == "/api/v2/match" {
                let body = #"{"matches":[{"episodeId":0,"animeTitle":"Ignore"},{"episodeId":42,"animeTitle":"Show","episodeTitle":"Ep 1"}]}"#
                return HTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
            if req.url.path == "/api/v2/comment/42" {
                let q = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(q.first(where: { $0.name == "withRelated" })?.value, "true")
                XCTAssertEqual(q.first(where: { $0.name == "chConvert" })?.value, "1")
                let body = """
                {"comments":[
                    {"p":"20.0,1,16777215","m":"later"},
                    {"p":"5.5,5,255","m":"earlier"},
                    {"p":"","m":"skip"}
                ]}
                """
                return HTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
            return HTTPResponse(statusCode: 404)
        }

        let client = DandanplayClient(apiBase: "https://mirror.example.com///", transport: transport, log: log)
        XCTAssertEqual(client.apiBase, "https://mirror.example.com")

        let matches = try await client.match(fileName: "Show.S01E01.mkv")
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches[0].episodeId, 42)
        XCTAssertEqual(transport.requests[0].url.host, "mirror.example.com")

        let comments = try await client.comments(episodeId: 42, chConvert: 1)
        XCTAssertEqual(comments.map(\.text), ["earlier", "later"])
        XCTAssertEqual(comments[0].timeMs, 5500)
        XCTAssertTrue(comments[0].isTop)
        XCTAssertTrue(comments[0].isColored)
    }

    func testDandanplayClientLogsAndThrowsOnNon200() async {
        let transport = DanmakuMockHTTP { _ in HTTPResponse(statusCode: 502) }
        let client = DandanplayClient(transport: transport, log: log)
        do {
            _ = try await client.match(fileName: "fail.mkv")
            XCTFail("Expected DandanplayError")
        } catch is DandanplayError {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        log.flush()
        let text = readLogText()
        XCTAssertTrue(text.contains("[lexinema.danmaku]"))
        XCTAssertTrue(text.contains("Failed to load danmaku"))
    }

    // MARK: - DanmakuFileParser (XMLParser)

    func testDanmakuFileParserDecodesEntitiesSkipsBadEntriesAndSorts() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <i>
          <d p="10.5,1,25,16777215,0,0,0,0">Tom &amp; Jerry &lt;3&gt;</d>
          <d p="not-a-number,1,25,0">bad time skipped</d>
          <d p="2.25,5,25,16711680">   </d>
          <d p="2.25,5,25,16711680">First &quot;quoted&quot; &#65;</d>
          <d p="5.0,4,25,0"><![CDATA[CDATA text]]></d>
        </i>
        """
        let comments = try DanmakuFileParser().parse(xml)
        XCTAssertEqual(comments.count, 3)
        XCTAssertEqual(comments[0].text, "First \"quoted\" A")
        XCTAssertEqual(comments[0].timeMs, 2250)
        XCTAssertEqual(comments[0].mode, 5)
        XCTAssertEqual(comments[0].color, 16_711_680)
        XCTAssertEqual(comments[1].text, "CDATA text")
        XCTAssertEqual(comments[2].text, "Tom & Jerry <3>")
    }

    func testDanmakuFileParserThrowsAndLogsOnEmptyOrInvalidXml() {
        XCTAssertThrowsError(try DanmakuFileParser().parse("not xml at all"))
        XCTAssertThrowsError(try DanmakuFileParser().parse("<i><d p=\"bad,1,25,0\">x</d></i>"))
        log.flush()
        let text = readLogText()
        XCTAssertTrue(text.contains("Could not parse this danmaku file"))
    }

    // MARK: - DanmakuFilter

    func testDanmakuFilterFiveTogglesAndColoredSwitch() {
        let comments = [
            DanmakuComment(timeMs: 100, mode: 1, color: 0xFFFFFF, text: "scroll"),
            DanmakuComment(timeMs: 200, mode: 5, color: 0xFFFFFF, text: "top"),
            DanmakuComment(timeMs: 300, mode: 4, color: 0xFFFFFF, text: "bottom"),
            DanmakuComment(timeMs: 400, mode: 7, color: 0xFFFFFF, text: "fixed"),
            DanmakuComment(timeMs: 500, mode: 1, color: 0xFF0000, text: "red"),
        ]
        XCTAssertEqual(DanmakuFilter(settings: DanmakuSettings(showScroll: false)).apply(comments).map(\.text), ["top", "bottom", "fixed"])
        XCTAssertEqual(DanmakuFilter(settings: DanmakuSettings(showTop: false)).apply(comments).count, 4)
        XCTAssertEqual(DanmakuFilter(settings: DanmakuSettings(showBottom: false)).apply(comments).count, 4)
        XCTAssertEqual(DanmakuFilter(settings: DanmakuSettings(showFixed: false)).apply(comments).count, 4)
        XCTAssertEqual(DanmakuFilter(settings: DanmakuSettings(showColored: false)).apply(comments).count, 4)
    }

    func testDanmakuFilterRegexAndInvalidRegexLiteralFallback() {
        let filter = DanmakuFilter(settings: DanmakuSettings(blockRules: [
            "   ",
            "spoiler\\d+",
            "[unclosed(literal",
        ]))
        XCTAssertFalse(filter.accepts(DanmakuComment(timeMs: 0, mode: 1, color: 0, text: "Huge SPOILER42 here")))
        XCTAssertFalse(filter.accepts(DanmakuComment(timeMs: 0, mode: 1, color: 0, text: "contains [unclosed(literal tag")))
        XCTAssertTrue(filter.accepts(DanmakuComment(timeMs: 0, mode: 1, color: 0, text: "safe comment")))
    }

    // MARK: - ChineseConverter (complete table parity)

    func testChineseConverterConversionsIdempotenceAndDirection() {
        XCTAssertEqual(ChineseConverter.toTraditional("弹幕"), "彈幕")
        XCTAssertEqual(ChineseConverter.toTraditional("视频播放器"), "視頻播放器")
        XCTAssertEqual(ChineseConverter.toTraditional("这个问题很简单"), "這個問題很簡單")
        XCTAssertEqual(ChineseConverter.toTraditional("彈幕已經加載完成"), "彈幕已經加載完成")
        XCTAssertEqual(ChineseConverter.toTraditional("ok 123 !!! 弹幕"), "ok 123 !!! 彈幕")

        XCTAssertEqual(ChineseConverter.toSimplified("彈幕"), "弹幕")
        XCTAssertEqual(ChineseConverter.toSimplified("視頻播放器"), "视频播放器")
        XCTAssertEqual(ChineseConverter.toSimplified("這個問題很簡單"), "这个问题很简单")
        XCTAssertEqual(ChineseConverter.toSimplified("後來"), "后来")
        XCTAssertEqual(ChineseConverter.toSimplified("皇后"), "皇后")
        XCTAssertEqual(ChineseConverter.toSimplified("頭髮"), "头发")
        XCTAssertEqual(ChineseConverter.toSimplified("發現"), "发现")
        XCTAssertEqual(ChineseConverter.toSimplified("弹幕已经加载完成"), "弹幕已经加载完成")

        XCTAssertEqual(DanmakuConversion.fromEnabled(true), .simplified)
        XCTAssertEqual(DanmakuConversion.fromEnabled(false), .none)
        XCTAssertEqual(ChineseConverter.convert("彈幕", .simplified), "弹幕")
        XCTAssertEqual(ChineseConverter.convert("弹幕", .traditional), "彈幕")
        XCTAssertEqual(ChineseConverter.convert("彈幕", .none), "彈幕")
    }

    func testChineseConverterLooksTraditionalAndTableScale() {
        XCTAssertEqual(ChineseConverter.looksTraditional("彈幕已經加載完成"), true)
        XCTAssertEqual(ChineseConverter.looksTraditional("弹幕已经加载完成"), false)
        XCTAssertNil(ChineseConverter.looksTraditional(""))
        XCTAssertNil(ChineseConverter.looksTraditional("hello 123 !!!"))

        XCTAssertEqual(ChineseConverter.simplifiedToTraditional.count, 2550)
        XCTAssertEqual(ChineseConverter.traditionalToSimplified.count, 3048)
    }

    // MARK: - DanmakuSession & Lane Allocation

    func testDanmakuSessionOffsetConversionAndWindowQuery() {
        let raw = [
            DanmakuComment(timeMs: 1000, mode: 1, color: 0, text: "彈幕"),
            DanmakuComment(timeMs: 5000, mode: 1, color: 0, text: "視頻播放器"),
            DanmakuComment(timeMs: 9000, mode: 5, color: 0, text: "頂部"),
        ]

        // Negative offset shifts 1000 -> -500 (dropped!).
        let sessionNeg = DanmakuSession(
            settings: DanmakuSettings(conversion: true, offsetMs: -1500),
            comments: raw
        )
        XCTAssertEqual(sessionNeg.count, 2)
        XCTAssertEqual(sessionNeg.comments[0].timeMs, 3500)
        XCTAssertEqual(sessionNeg.comments[0].text, "视频播放器")
        XCTAssertEqual(sessionNeg.comments[1].timeMs, 7500)
        XCTAssertEqual(sessionNeg.comments[1].text, "顶部")

        // Window query [3500, 7500) is half-open.
        let window = sessionNeg.commentsIn(fromMs: 3500, toMs: 7500)
        XCTAssertEqual(window.map(\.text), ["视频播放器"])

        // Positive offset delays all comments.
        let sessionPos = DanmakuSession(settings: DanmakuSettings(offsetMs: 2000), comments: raw)
        XCTAssertEqual(sessionPos.comments.map(\.timeMs), [3000, 7000, 11_000])
    }

    func testScrollAndFixedLaneAllocationPreventsOverlap() {
        let settings = DanmakuSettings(speed: 2.0)
        let lifetime = DanmakuSession.scrollLifetimeMs(settings: settings)
        XCTAssertEqual(lifetime, 4000)

        let liveScroll = [
            LiveDanmaku(comment: DanmakuComment(timeMs: 0, mode: 1, color: 0, text: "a"), lane: 0, enteredAtMs: 1000),
        ]
        // At 1000 + 2199 (< 0.55 * 4000 = 2200), lane 0 is still occupied -> picks lane 1.
        XCTAssertEqual(DanmakuSession.pickScrollLane(live: liveScroll, nowMs: 3199, lifetimeMs: lifetime), 1)
        // At 1000 + 2200, lane 0 is free again.
        XCTAssertEqual(DanmakuSession.pickScrollLane(live: liveScroll, nowMs: 3200, lifetimeMs: lifetime), 0)

        let liveFixed = [
            LiveDanmaku(comment: DanmakuComment(timeMs: 0, mode: 5, color: 0, text: "top"), lane: 0, enteredAtMs: 1000),
        ]
        // Top lane 0 occupied for 5000 ms; bottom lane 0 is independent and free.
        XCTAssertEqual(DanmakuSession.pickFixedLane(live: liveFixed, nowMs: 5999, bottom: false), 1)
        XCTAssertEqual(DanmakuSession.pickFixedLane(live: liveFixed, nowMs: 6000, bottom: false), 0)
        XCTAssertEqual(DanmakuSession.pickFixedLane(live: liveFixed, nowMs: 2000, bottom: true), 0)
    }

    func testDandanplayClientDefaultApiBaseAndTransportError() async {
        let transport = DanmakuMockHTTP { _ in throw URLError(.notConnectedToInternet) }
        let client = DandanplayClient(apiBase: "   ", transport: transport, log: log)
        XCTAssertEqual(client.apiBase, DandanplayClient.defaultApiBase)
        do {
            _ = try await client.comments(episodeId: 1)
            XCTFail("Expected DandanplayError")
        } catch is DandanplayError {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        log.flush()
        XCTAssertTrue(readLogText().contains("Failed to load danmaku"))
    }

    func testDanmakuFileParserRejectsEmptyAndMissingPAttribute() {
        XCTAssertThrowsError(try DanmakuFileParser().parse(""))
        XCTAssertThrowsError(try DanmakuFileParser().parse("<i><d>no p attr</d></i>"))
    }

    func testDanmakuFilterMultipleRulesAndEmptyInput() {
        let emptyFilter = DanmakuFilter(settings: DanmakuSettings(blockRules: ["", "   "]))
        XCTAssertTrue(emptyFilter.accepts(DanmakuComment(timeMs: 0, mode: 1, color: 0, text: "anything")))

        let filter = DanmakuFilter(settings: DanmakuSettings(blockRules: ["^first$", "剧透"]))
        XCTAssertFalse(filter.accepts(DanmakuComment(timeMs: 0, mode: 1, color: 0, text: "FIRST")))
        XCTAssertFalse(filter.accepts(DanmakuComment(timeMs: 0, mode: 1, color: 0, text: "前方剧透警告")))
        XCTAssertTrue(filter.accepts(DanmakuComment(timeMs: 0, mode: 1, color: 0, text: "first line")))
    }

    func testDanmakuSessionEmptyCommentsAndScrollLifetimeGuard() {
        let emptySession = DanmakuSession(settings: DanmakuSettings(), comments: [])
        XCTAssertEqual(emptySession.count, 0)
        XCTAssertTrue(emptySession.commentsIn(fromMs: 0, toMs: 1000).isEmpty)

        XCTAssertEqual(DanmakuSession.scrollLifetimeMs(settings: DanmakuSettings(speed: 0)), 8000)
        XCTAssertEqual(DanmakuSession.scrollLifetimeMs(settings: DanmakuSettings(speed: -1)), 8000)
        XCTAssertEqual(DanmakuSession.scrollLifetimeMs(settings: DanmakuSettings(speed: 1.0)), 8000)
    }

    func testChineseConverterEmptyAndNonBmpPreserved() {
        XCTAssertEqual(ChineseConverter.toTraditional(""), "")
        XCTAssertEqual(ChineseConverter.toSimplified(""), "")
        XCTAssertEqual(ChineseConverter.toSimplified("hello 🎉 彈幕"), "hello 🎉 弹幕")
    }

    func testPickScrollLaneSkipsOccupiedMultipleLanes() {
        let live = [
            LiveDanmaku(comment: DanmakuComment(timeMs: 0, mode: 1, color: 0, text: "a"), lane: 0, enteredAtMs: 1000),
            LiveDanmaku(comment: DanmakuComment(timeMs: 0, mode: 1, color: 0, text: "b"), lane: 1, enteredAtMs: 1500),
            LiveDanmaku(comment: DanmakuComment(timeMs: 0, mode: 1, color: 0, text: "c"), lane: 2, enteredAtMs: 2000),
        ]
        XCTAssertEqual(DanmakuSession.pickScrollLane(live: live, nowMs: 2500, lifetimeMs: 8000), 3)
        // Lane 0 clears at 1000 + 4400 = 5400.
        XCTAssertEqual(DanmakuSession.pickScrollLane(live: live, nowMs: 5400, lifetimeMs: 8000), 0)
    }

    func testCommentsInBinarySearchHandlesDuplicatesAndBoundaries() {
        let comments = [
            DanmakuComment(timeMs: 1000, mode: 1, color: 0, text: "a"),
            DanmakuComment(timeMs: 2000, mode: 1, color: 0, text: "b1"),
            DanmakuComment(timeMs: 2000, mode: 1, color: 0, text: "b2"),
            DanmakuComment(timeMs: 2000, mode: 1, color: 0, text: "b3"),
            DanmakuComment(timeMs: 5000, mode: 1, color: 0, text: "c"),
            DanmakuComment(timeMs: 8000, mode: 1, color: 0, text: "d"),
        ]
        let session = DanmakuSession(settings: DanmakuSettings(), comments: comments)

        // Exact lo hit + exact hi exclusion + all same-millisecond duplicates returned.
        XCTAssertEqual(session.commentsIn(fromMs: 2000, toMs: 5000).map(\.text), ["b1", "b2", "b3"])
        // Include both 2000 and 5000 when hi > 5000.
        XCTAssertEqual(session.commentsIn(fromMs: 2000, toMs: 5001).map(\.text), ["b1", "b2", "b3", "c"])
        // Out-of-range before first / after last / empty interval.
        XCTAssertTrue(session.commentsIn(fromMs: 0, toMs: 1000).isEmpty)
        XCTAssertEqual(session.commentsIn(fromMs: 0, toMs: 1001).map(\.text), ["a"])
        XCTAssertTrue(session.commentsIn(fromMs: 8001, toMs: 10_000).isEmpty)
        XCTAssertEqual(session.commentsIn(fromMs: 8000, toMs: 10_000).map(\.text), ["d"])
        XCTAssertTrue(session.commentsIn(fromMs: 5000, toMs: 5000).isEmpty)
        XCTAssertTrue(session.commentsIn(fromMs: 6000, toMs: 4000).isEmpty)
        // Entire range.
        XCTAssertEqual(session.commentsIn(fromMs: -100, toMs: 99_999).count, 6)
    }
}
