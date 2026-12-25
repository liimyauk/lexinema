import CoreFoundation
import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaPlayback
import LexinemaSources
import XCTest
@testable import LexinemaLearning

/// Minimal Matroska builder for `EmbeddedSubtitleReader` and `SubtitleLanguage` tests.
private enum LearningMkvBuilder {
    static func vint(_ value: Int) -> [UInt8] {
        for n in 1...8 {
            let limit = (1 << (7 * n)) - 1
            if value < limit {
                let marked = (1 << (7 * n)) | value
                return (0..<n).map { UInt8((marked >> (8 * (n - 1 - $0))) & 0xFF) }
            }
        }
        fatalError("vint overflow")
    }

    static func uintBytes(_ value: Int) -> [UInt8] {
        var n = 1
        while value >= (1 << (8 * n)) { n += 1 }
        return (0..<n).map { UInt8((value >> (8 * (n - 1 - $0))) & 0xFF) }
    }

    static func idBytes(_ id: Int) -> [UInt8] {
        let n = (id.bitWidth - id.leadingZeroBitCount + 7) / 8
        return (0..<max(1, n)).map { UInt8((id >> (8 * (max(1, n) - 1 - $0))) & 0xFF) }
    }

    static func el(_ id: Int, _ payload: [UInt8]) -> [UInt8] {
        idBytes(id) + vint(payload.count) + payload
    }

    static func els(_ id: Int, _ children: [[UInt8]]) -> [UInt8] {
        el(id, children.flatMap { $0 })
    }

    static func u(_ id: Int, _ value: Int) -> [UInt8] { el(id, uintBytes(value)) }
    static func s(_ id: Int, _ text: String) -> [UInt8] { el(id, Array(text.utf8)) }

    struct Track {
        let number: Int
        let codecId: String
        var language: String? = nil
        var name: String? = nil
        var isDefault: Bool = false
        var cues: [(Int, String)] = []
    }

    static func build(tracks: [Track], durationMs: Int = 6000) -> Data {
        let header = els(0x1A45DFA3, [
            u(0x4286, 1), u(0x42F7, 1), u(0x42F2, 4), u(0x42F3, 8),
            s(0x4282, "matroska"), u(0x4287, 4), u(0x4285, 2),
        ])
        let bits = (Double(durationMs) / 1000.0).bitPattern
        let durationBytes = (0..<8).map { UInt8((bits >> (8 * (7 - $0))) & 0xFF) }
        let info = els(0x1549A966, [
            u(0x2AD7B1, 1_000_000), el(0x4489, durationBytes),
            s(0x4D80, "lexinema"), s(0x5741, "lexinema"),
        ])

        var entries: [[UInt8]] = []
        for t in tracks {
            var fields: [[UInt8]] = [
                u(0xD7, t.number), u(0x73C5, t.number), u(0x83, 17), s(0x86, t.codecId),
                els(0xE0, [u(0xB0, 320), u(0xBA, 240)]),
            ]
            if let lang = t.language { fields.append(s(0x22B59C, lang)) }
            if let name = t.name { fields.append(s(0x536E, name)) }
            if t.isDefault { fields.append(u(0x88, 1)) }
            entries.append(el(0xAE, fields.flatMap { $0 }))
        }
        let tracksEl = el(0x1654AE6B, entries.flatMap { $0 })

        var clusterChildren: [[UInt8]] = [u(0xE7, 0)]
        for t in tracks {
            for (ms, text) in t.cues {
                var payload: [UInt8] = [UInt8(0x80 | t.number)]
                payload += [UInt8((ms >> 8) & 0xFF), UInt8(ms & 0xFF)]
                payload.append(0x00)
                payload += Array(text.utf8)
                let block = el(0xA1, payload)
                clusterChildren.append(el(0xA0, block + u(0x9B, 2000)))
            }
        }
        let clusterEl = el(0x1F43B675, clusterChildren.flatMap { $0 })
        return Data(header + el(0x18538067, info + tracksEl + clusterEl))
    }
}

final class EncodingLanguageAndSubtitlesTests: XCTestCase {
    private var tempDir: URL!
    private var db: LexinemaDatabase!
    private var sourceId: Int!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_enc_sub_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        db = try LexinemaDatabase.open(tempDir.appendingPathComponent("test.sqlite").path)
        sourceId = SourcesRepository(db).insert(SourceRow(type: "local", name: "Local"))
    }

    override func tearDownWithError() throws {
        db.close()
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func encode(_ string: String, iana: String) -> Data {
        let cfEnc = CFStringConvertIANACharSetNameToEncoding(iana as CFString)
        XCTAssertNotEqual(cfEnc, kCFStringEncodingInvalidId)
        let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
        let data = string.data(using: String.Encoding(rawValue: nsEnc))
        XCTAssertNotNil(data)
        return data ?? Data()
    }

    // MARK: - TextEncodingService (real CUchardet)

    func testTextEncodingDetectsAndDecodesUtf8AndBom() throws {
        let utf8Data = Data("你好，这是一段标准的 UTF-8 中文字幕文本，包含足够多的字符以供识别。".utf8)
        XCTAssertEqual(TextEncodingService.detect(utf8Data)?.uppercased(), "UTF-8")
        XCTAssertEqual(TextEncodingService.decodeText(utf8Data), "你好，这是一段标准的 UTF-8 中文字幕文本，包含足够多的字符以供识别。")

        let bomData = Data([0xEF, 0xBB, 0xBF]) + Data("BOM 字幕".utf8)
        XCTAssertEqual(TextEncodingService.decodeText(bomData), "BOM 字幕")

        let fileURL = tempDir.appendingPathComponent("utf8.srt")
        try bomData.write(to: fileURL)
        XCTAssertEqual(try TextEncodingService.readTextFile(at: fileURL.path), "BOM 字幕")
    }

    func testTextEncodingDetectsAndDecodesGBK() {
        let sample = "你好，欢迎来到电影世界！今天天气真好，我们一起看一部非常经典的科幻电影，感受字幕自动编码识别的力量。"
        let gbkData = encode(sample, iana: "GB18030")
        let detected = TextEncodingService.detect(gbkData)?.uppercased() ?? ""
        XCTAssertTrue(detected.contains("GB") || detected.contains("18030"), "Expected GB charset, got \(detected)")
        XCTAssertEqual(TextEncodingService.decodeText(gbkData), sample)
    }

    func testTextEncodingDetectsAndDecodesBig5() {
        let sample = "歡迎來到電影世界！今天我們一起看一部非常經典的電影，測試繁體中文字幕的自動編碼辨識與解碼功能是否正確。"
        let big5Data = encode(sample, iana: "Big5")
        let detected = TextEncodingService.detect(big5Data)?.uppercased() ?? ""
        XCTAssertTrue(detected.contains("BIG5"), "Expected Big5 charset, got \(detected)")
        XCTAssertEqual(TextEncodingService.decodeText(big5Data), sample)
    }

    func testTextEncodingDetectsAndDecodesShiftJIS() {
        let sample = "こんにちは、映画の世界へようこそ！今日はとても良い天気ですね。みんなで一緒に楽しい時間を過ごしましょう。"
        let sjisData = encode(sample, iana: "Shift_JIS")
        let detected = TextEncodingService.detect(sjisData)?.uppercased() ?? ""
        XCTAssertTrue(detected.contains("SHIFT") || detected.contains("SJIS"), "Expected Shift_JIS, got \(detected)")
        XCTAssertEqual(TextEncodingService.decodeText(sjisData), sample)
    }

    func testTextEncodingLossyFallbackOnInvalidBytes() {
        // Explicit invalid charset returns nil from `decode`.
        XCTAssertNil(TextEncodingService.decode(Data([0x41, 0x42]), charset: "nonexistent-charset-xyz"))
        // Overlong / invalid UTF-8 bytes decoded with lossy UTF-8 produce U+FFFD without throwing.
        let invalidUtf8 = Data([0xC0, 0xAF, 0xFF])
        XCTAssertTrue(String(decoding: invalidUtf8, as: UTF8.self).contains("\u{FFFD}"))
        XCTAssertNil(TextEncodingService.detect(Data()))
        // `decodeText` never throws even on arbitrary binary bytes.
        XCTAssertFalse(TextEncodingService.decodeText(invalidUtf8).isEmpty)
    }

    func testTextEncodingExplicitCharsetDecodeAndEmptyInput() {
        XCTAssertNil(TextEncodingService.decode(Data([0xFF]), charset: "UTF-8"))
        XCTAssertEqual(TextEncodingService.decode(Data("plain".utf8), charset: ""), "plain")
        XCTAssertEqual(TextEncodingService.decodeText(Data()), "")
    }

    // MARK: - LanguageDetectorService (real NLLanguageRecognizer)

    func testLanguageDetectorRecognizesEnZhJaAndThrowsOnEmpty() throws {
        let detector = LanguageDetectorService()

        let en = try detector.detectDetailed("Practice makes perfect every single day in English.")
        XCTAssertTrue(en.language.hasPrefix("en"))
        XCTAssertGreaterThan(en.confidence, 0.5)
        XCTAssertFalse(en.hypotheses.isEmpty)
        XCTAssertEqual(detector.detect("Practice makes perfect every single day in English."), "en")

        let zh = try detector.detectDetailed("这是一段非常清晰的自然语言处理简体中文字幕测试。")
        XCTAssertTrue(zh.language.hasPrefix("zh"))
        XCTAssertEqual(detector.detect("这是一段非常清晰的自然语言处理简体中文字幕测试。"), "zh-CN")

        let ja = try detector.detectDetailed("こんにちは、今日はとても良い天気ですね。映画を見ましょう。")
        XCTAssertTrue(ja.language.hasPrefix("ja"))
        XCTAssertEqual(detector.detect("こんにちは、今日はとても良い天気ですね。映画を見ましょう。"), "ja")

        do {
            _ = try detector.detectDetailed("   ")
            XCTFail("Expected LanguageDetectorError")
        } catch let error as LanguageDetectorError {
            XCTAssertEqual(error.message, "Language detection failed")
        }
    }

    func testLanguageNormalizationAndHeuristics() {
        XCTAssertEqual(LanguageDetectorService.normalizeDetectedLanguage("zh-Hans-CN"), "zh-CN")
        XCTAssertEqual(LanguageDetectorService.normalizeDetectedLanguage("zh-Hant"), "zh-TW")
        XCTAssertEqual(LanguageDetectorService.normalizeDetectedLanguage("eng"), "en")
        XCTAssertEqual(LanguageDetectorService.normalizeDetectedLanguage("chi"), "zh-CN")
        XCTAssertEqual(LanguageDetectorService.normalizeDetectedLanguage("jpn"), "ja")
        XCTAssertEqual(LanguageDetectorService.normalizeDetectedLanguage("ger"), "de")
        XCTAssertNil(LanguageDetectorService.normalizeDetectedLanguage("  "))

        XCTAssertEqual(LanguageDetectorService.heuristicLanguage("안녕하세요 반갑습니다"), "ko")
        XCTAssertEqual(LanguageDetectorService.heuristicLanguage("Привет, мир"), "ru")
        XCTAssertNil(LanguageDetectorService.heuristicLanguage("123 --- !!!"))
    }

    // MARK: - SubtitleLanguage

    func testDetectSubtitleTrackLanguagesCachesUnlabeledTracks() async throws {
        let mkv = LearningMkvBuilder.build(tracks: [
            .init(number: 1, codecId: "S_TEXT/UTF8", language: "eng", cues: [(1000, "Hello world.")]),
            .init(number: 2, codecId: "S_TEXT/UTF8", cues: [
                (1000, "这是一段用于自动语言检测的中文字幕。"),
                (3000, "今天我们来看一部精彩的电影。"),
            ]),
        ])
        let index = try await MkvSubtitleIndex.open(data: mkv)
        let cache = SubtitleTrackLanguagesRepository(db)

        let first = await detectSubtitleTrackLanguages(
            index: index,
            cache: cache,
            sourceId: sourceId,
            remoteKey: "/movies/demo.mkv",
            learningEnabled: true
        )
        XCTAssertEqual(first.byTrackNumber[1], ["en"])
        XCTAssertEqual(first.byTrackNumber[2], ["zh-CN"])
        XCTAssertEqual(first.detectedCount, 1)
        XCTAssertTrue(first.hadKnownLanguages)
        XCTAssertEqual(cache.languages(sourceId, "/movies/demo.mkv", embeddedTrackKey(2)), ["zh-CN"])
        XCTAssertTrue(isLearningSourceLanguage("en-US"))
        XCTAssertFalse(isLearningSourceLanguage("zh-CN"))

        // Second run reuses cache (detectedCount == 0).
        let second = await detectSubtitleTrackLanguages(
            index: index,
            cache: cache,
            sourceId: sourceId,
            remoteKey: "/movies/demo.mkv"
        )
        XCTAssertEqual(second.detectedCount, 0)
        XCTAssertEqual(second.byTrackNumber[2], ["zh-CN"])
    }

    // MARK: - EmbeddedSubtitleReader (real CLexinemaFrameGrabber + fallback)

    func testEmbeddedSubtitleReaderExtractsRealMkvViaFrameGrabber() async throws {
        let mkv = LearningMkvBuilder.build(tracks: [
            .init(number: 1, codecId: "S_TEXT/UTF8", language: "eng", cues: [
                (1000, "First native cue"),
                (4000, "Second native cue"),
            ]),
        ])
        let fileURL = tempDir.appendingPathComponent("native.mkv")
        try mkv.write(to: fileURL)

        let reader = EmbeddedSubtitleReader()
        let result = try await reader.read(mediaPath: fileURL.path, preferredLanguage: "en")
        XCTAssertEqual(result.track.trackNumber, 1)
        XCTAssertEqual(result.cues.count, 2)
        XCTAssertEqual(result.cues[0].text, "First native cue")
        XCTAssertEqual(result.cues[1].text, "Second native cue")
    }

    func testEmbeddedSubtitleReaderFallsBackToMkvIndexOnNativeFailure() async throws {
        let mkv = LearningMkvBuilder.build(tracks: [
            .init(number: 1, codecId: "S_TEXT/UTF8", language: "eng", cues: [(1000, "English line")]),
            .init(number: 2, codecId: "S_TEXT/UTF8", cues: [(2000, "Fallback Chinese line")]),
        ])
        let fileURL = tempDir.appendingPathComponent("fallback.mkv")
        try mkv.write(to: fileURL)

        let reader = EmbeddedSubtitleReader { _, _, _ in
            throw EmbeddedSubtitleError("simulated native failure")
        }
        let result = try await reader.read(
            mediaPath: fileURL.path,
            preferredLanguage: "zh-CN",
            resolveTrackLanguages: { _ in [2: ["zh-CN"]] }
        )
        XCTAssertEqual(result.track.trackNumber, 2)
        XCTAssertEqual(result.cues.first?.text, "Fallback Chinese line")
    }

    func testEmbeddedSubtitleReaderThrowsNoneForSubtitlelessMkv() async throws {
        let mkv = LearningMkvBuilder.build(tracks: [])
        let fileURL = tempDir.appendingPathComponent("empty.mkv")
        try mkv.write(to: fileURL)

        let reader = EmbeddedSubtitleReader()
        do {
            _ = try await reader.read(mediaPath: fileURL.path)
            XCTFail("Expected EmbeddedSubtitleError.none()")
        } catch let error as EmbeddedSubtitleError {
            XCTAssertEqual(error, EmbeddedSubtitleError.none())
        }
    }

    // MARK: - OpenSubtitlesClient & movieHash

    func testOpenSubtitlesClientLoginSearchAndDownload() async throws {
        let transport = MockHTTPTransport { req in
            switch req.url.path {
            case "/api/v1/login":
                return HTTPResponse(statusCode: 200, body: Data(#"{"token":"jwt-abc"}"#.utf8))
            case "/api/v1/subtitles":
                XCTAssertEqual(req.headers["Authorization"], "Bearer jwt-abc")
                XCTAssertEqual(req.headers["ApiKey"], "test-key")
                let body = """
                {"data":[{"attributes":{"release":"Movie.1080p","language":"zh-cn","download_count":42,"url":"https://os.example/1","files":[{"file_id":999}]}}]}
                """
                return HTTPResponse(statusCode: 200, body: Data(body.utf8))
            case "/api/v1/download":
                return HTTPResponse(statusCode: 200, body: Data(#"{"link":"https://cdn.example/sub.srt"}"#.utf8))
            default:
                return HTTPResponse(statusCode: 404)
            }
        }

        let client = OpenSubtitlesClient(apiKey: "test-key", username: "u", password: "p", transport: transport)
        let ok = await client.login()
        XCTAssertTrue(ok)
        let isAuth = await client.isAuthenticated
        XCTAssertTrue(isAuth)

        let hits = await client.search(hash: "0123456789abcdef", fileSize: 100, fileName: "Movie")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].fileId, 999)
        XCTAssertEqual(hits[0].downloadCount, 42)

        let link = try await client.downloadSubtitle(fileId: 999)
        XCTAssertEqual(link, "https://cdn.example/sub.srt")
    }

    func testMovieHashDeterministicSmallAndLargeFiles() throws {
        // 16-byte file: size=16 + head(1+2) + tail(1+2) = 16 + 6 = 22 = 0x16.
        var small = Data(count: 16)
        small[0] = 1
        small[8] = 2
        let smallURL = tempDir.appendingPathComponent("small.bin")
        try small.write(to: smallURL)
        XCTAssertEqual(try movieHash(filePath: smallURL.path), "0000000000000016")

        // 131_072-byte (128 KiB) file: head has 1 at offset 0, tail has 3 at last 8-byte slot.
        // Expected: 131072 + 1 + 3 = 131076 = 0x20004.
        var large = Data(count: 131_072)
        large[0] = 1
        large[131_064] = 3
        let largeURL = tempDir.appendingPathComponent("large.bin")
        try large.write(to: largeURL)
        XCTAssertEqual(try movieHash(filePath: largeURL.path), "0000000000020004")
    }

    func testSubtitleLanguageFallsBackToTitleCluesWhenNoCues() async throws {
        let mkv = LearningMkvBuilder.build(tracks: [
            .init(number: 1, codecId: "S_TEXT/UTF8", name: "简体中文", cues: []),
            .init(number: 2, codecId: "S_TEXT/UTF8", name: "Mystery", cues: []),
        ])
        let index = try await MkvSubtitleIndex.open(data: mkv)
        let cache = SubtitleTrackLanguagesRepository(db)
        let detected = await detectSubtitleTrackLanguages(
            index: index,
            cache: cache,
            sourceId: sourceId,
            remoteKey: "/movies/title_clues.mkv"
        )
        XCTAssertEqual(detected.byTrackNumber[1], ["zh-CN"])
        XCTAssertNil(detected.byTrackNumber[2])
        XCTAssertEqual(detected.remainingCount, 1)
    }

    func testLanguageNormalizationHandlesFrenchKoreanTraditionalAliases() {
        XCTAssertEqual(LanguageDetectorService.normalizeDetectedLanguage("fre"), "fr")
        XCTAssertEqual(LanguageDetectorService.normalizeDetectedLanguage("fra"), "fr")
        XCTAssertEqual(LanguageDetectorService.normalizeDetectedLanguage("kor"), "ko")
        XCTAssertEqual(LanguageDetectorService.normalizeDetectedLanguage("zh_TW"), "zh-TW")
        XCTAssertEqual(LanguageDetectorService.normalizeDetectedLanguage("zh-cht"), "zh-TW")
    }

    func testEmbeddedSubtitleReaderNonMkvUsesNativeExtractor() async throws {
        let ass = "Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,MP4 subtitle"
        let reader = EmbeddedSubtitleReader { _, _, _ in ass }
        let cues = try await reader.read(mediaPath: "/movies/clip.mp4")
        XCTAssertEqual(cues.cues.count, 1)
        XCTAssertEqual(cues.cues[0].text, "MP4 subtitle")
    }

    func testEmbeddedSubtitleReaderPicksDefaultTrackWithoutPreference() async throws {
        let mkv = LearningMkvBuilder.build(tracks: [
            .init(number: 1, codecId: "S_TEXT/UTF8", language: "jpn", cues: [(1000, "JP")]),
            .init(number: 2, codecId: "S_TEXT/UTF8", language: "eng", isDefault: true, cues: [(1000, "EN")]),
        ])
        let fileURL = tempDir.appendingPathComponent("default_track.mkv")
        try mkv.write(to: fileURL)

        let reader = EmbeddedSubtitleReader { _, ordinal, _ in
            "Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Ordinal \(ordinal)"
        }
        let result = try await reader.read(mediaPath: fileURL.path)
        XCTAssertEqual(result.track.trackNumber, 2)
        XCTAssertEqual(result.cues.first?.text, "Ordinal 1")
    }

    func testOpenSubtitlesClientLoginAndSearchFailurePaths() async {
        let transport = MockHTTPTransport { _ in HTTPResponse(statusCode: 401) }
        let client = OpenSubtitlesClient(apiKey: "k", username: "u", password: "p", transport: transport)
        let ok = await client.login()
        XCTAssertFalse(ok)
        let hits = await client.search(hash: "0000000000000000", fileSize: 10)
        XCTAssertTrue(hits.isEmpty)

        do {
            _ = try await client.downloadSubtitle(fileId: 1)
            XCTFail("Expected OpenSubtitlesError")
        } catch is OpenSubtitlesError {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
