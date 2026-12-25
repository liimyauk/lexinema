import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaSources
import Observation
import XCTest
@testable import LexinemaLearning

final class MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) async throws -> HTTPResponse

    private let lock = NSLock()
    private var _requests: [HTTPRequest] = []
    private let handler: Handler

    init(handler: @escaping Handler) {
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

final class WordTokenAndDictionaryTests: XCTestCase {
    private var tempDir: URL!
    private var db: LexinemaDatabase!
    private var repo: LearningCacheRepository!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_learning_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        db = try LexinemaDatabase.open(tempDir.appendingPathComponent("test.sqlite").path)
        repo = LearningCacheRepository(db)
    }

    override func tearDownWithError() throws {
        db.close()
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - WordToken

    func testNormalizeWordTokenHandlesCurlyQuotesHyphensAndEdgePunctuation() {
        XCTAssertEqual(normalizeWordToken("don’t"), "don't")
        XCTAssertEqual(normalizeWordToken("‘hello’"), "hello")
        XCTAssertEqual(normalizeWordToken("O\u{02BC}Brien,"), "O'Brien")
        XCTAssertEqual(normalizeWordToken("in-law!"), "in-law")
        XCTAssertEqual(normalizeWordToken("-well-"), "well")
        XCTAssertEqual(normalizeWordToken("it＇s"), "it's")
        XCTAssertEqual(normalizeWordToken("123..."), "")
        XCTAssertEqual(normalizeWordToken("“serendipity”."), "serendipity")
    }

    func testFindWordOccurrencesWholeWordBoundaries() {
        let sentence = "A thing in the in-law box."
        let hits = findWordOccurrences(in: sentence, word: "in")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].substring(in: sentence), "in")
        XCTAssertEqual(hits[0].start, 8)
        XCTAssertEqual(hits[0].end, 10)
    }

    func testFindWordOccurrencesCurlyApostropheAndSingleQuotes() {
        let s1 = "I really don’t know."
        XCTAssertEqual(findWordOccurrences(in: s1, word: "don’t").map { $0.substring(in: s1) }, ["don’t"])
        XCTAssertTrue(findWordOccurrences(in: s1, word: "dont").isEmpty)

        let s2 = "I don’t know why don’t you."
        XCTAssertEqual(findWordOccurrences(in: s2, word: "don't").map { $0.substring(in: s2) }, ["don’t", "don’t"])

        let s3 = "He said 'hello' to me."
        XCTAssertEqual(findWordOccurrences(in: s3, word: "hello").map { $0.substring(in: s3) }, ["hello"])

        let s4 = "It's O'Brien here."
        XCTAssertEqual(findWordOccurrences(in: s4, word: "O'Brien").map { $0.substring(in: s4) }, ["O'Brien"])

        let s5 = "It's O'Brien's book."
        XCTAssertTrue(findWordOccurrences(in: s5, word: "O'Brien").isEmpty)
    }

    func testFindWordOccurrencesCaseInsensitiveAndEmptyInputs() {
        let sentence = "Serendipity brings pure SERENDIPITY."
        let hits = findWordOccurrences(in: sentence, word: "serendipity")
        XCTAssertEqual(hits.map { $0.substring(in: sentence) }, ["Serendipity", "SERENDIPITY"])
        XCTAssertTrue(findWordOccurrences(in: "", word: "test").isEmpty)
        XCTAssertTrue(findWordOccurrences(in: "hello", word: "123").isEmpty)
    }

    func testFindWordOccurrencesPreservesCharacterIndicesAfterEmoji() {
        let sentence = "🎬 It’s don’t panic!"
        let hits = findWordOccurrences(in: sentence, word: "don't")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].substring(in: sentence), "don’t")
    }

    // MARK: - DictionaryEntry

    func testDictionaryEntryEncodeDecodeRoundTripAndMalformedFallback() {
        let entry = DictionaryEntry(
            word: "switch",
            pronunciation: "swɪtʃ",
            phonetics: [
                DictionaryPhonetic(label: "美", value: "swɪtʃ"),
                DictionaryPhonetic(label: "英", value: "swɪtʃ"),
            ],
            definitions: [
                DictionaryDefinition(pos: "v.", meanings: ["切换", "改变"]),
                DictionaryDefinition(pos: "n.", meanings: ["开关"]),
            ],
            examples: [
                DictionaryExample(text: "Switch off the lights.", translation: "关灯。"),
            ],
            usAudioUrl: "https://cn.bing.com/dict/us.mp3",
            ukAudioUrl: "https://cn.bing.com/dict/uk.mp3"
        )
        let json = entry.encode()
        let decoded = DictionaryEntry.decode(json)
        XCTAssertEqual(decoded, entry)
        XCTAssertTrue(decoded.hasContent)

        let bad = DictionaryEntry.decode("not json", fallbackWord: "oops")
        XCTAssertEqual(bad.word, "oops")
        XCTAssertFalse(bad.hasContent)
    }

    func testDictionaryPhoneticDisplayLabel() {
        let previous = S.currentLanguage
        defer { S.useLanguage(previous) }
        S.useLanguage(.english)
        XCTAssertEqual(DictionaryPhonetic(label: "英", value: "kæt").displayLabel, "UK")
        XCTAssertEqual(DictionaryPhonetic(label: "美", value: "kæt").displayLabel, "US")
        XCTAssertEqual(DictionaryPhonetic(label: "RP", value: "kæt").displayLabel, "RP")
        S.useLanguage(.simplifiedChinese)
        XCTAssertEqual(DictionaryPhonetic(label: "英", value: "kæt").displayLabel, "英")
        XCTAssertEqual(DictionaryPhonetic(label: "美", value: "kæt").displayLabel, "美")
    }

    // MARK: - parseBingDictionary

    func testParseBingDictionaryModernMarkup() {
        let html = """
        <div class="hd_prUS b_primtxt">美&#160;[sw&#618;t&#643;]</div>
        <div class="hd_pr b_primtxt">英国&#160;[sw&#618;t&#643;]</div>
        <a id="bigaud_us" data-mp3link="/dict/mediamp3?blob=us&amp;v=1"></a>
        <a data-mp3link="/dict/mediamp3?blob=uk" id="bigaud_uk"></a>
        <ul>
          <li><span class="pos">v.</span><span class="def b_regtxt">切换；改变</span></li>
          <li><span class="pos">v.</span><span class="def b_regtxt">转换</span></li>
          <li><span class="pos web">网络</span><span class="def b_regtxt">开关</span></li>
        </ul>
        <div class="sen_en b_regtxt"><a>Switch</a> <a>off</a> <a>the</a> light.</div>
        <div class="sen_cn b_regtxt">关掉灯。</div>
        """
        let entry = parseBingDictionary(word: "switch", html: html, audioBase: "https://cn.bing.com")
        XCTAssertEqual(entry.phonetics.count, 2)
        XCTAssertEqual(entry.phonetics[0], DictionaryPhonetic(label: "美", value: "swɪtʃ"))
        XCTAssertEqual(entry.phonetics[1], DictionaryPhonetic(label: "英", value: "swɪtʃ"))
        XCTAssertEqual(entry.definitions.count, 2)
        XCTAssertEqual(entry.definitions[0], DictionaryDefinition(pos: "v.", meanings: ["切换", "改变", "转换"]))
        XCTAssertEqual(entry.definitions[1], DictionaryDefinition(pos: "网络", meanings: ["开关"]))
        XCTAssertEqual(entry.examples, [DictionaryExample(text: "Switch off the light.", translation: "关掉灯。")])
        XCTAssertEqual(entry.usAudioUrl, "https://cn.bing.com/dict/mediamp3?blob=us&v=1")
        XCTAssertEqual(entry.ukAudioUrl, "https://cn.bing.com/dict/mediamp3?blob=uk")
    }

    func testParseBingDictionaryLegacyMarkupAndEntities() {
        let html = """
        <div class="hd_prUK">UK [&#230;pl]</div>
        <span class="pos">n.</span><span class="def">苹果 &amp; 水果</span>
        <b class="sen_eg">An apple a day.</b><b class="sen_ch">一天一苹果。</b>
        """
        let entry = parseBingDictionary(word: "apple", html: html)
        XCTAssertEqual(entry.phonetics, [DictionaryPhonetic(label: "英", value: "æpl")])
        XCTAssertEqual(entry.definitions, [DictionaryDefinition(pos: "n.", meanings: ["苹果 & 水果"])])
        XCTAssertEqual(entry.examples, [DictionaryExample(text: "An apple a day.", translation: "一天一苹果。")])
    }

    // MARK: - DictionaryClient

    func testDictionaryClientFallsBackToCnBingOnEmptyShell() async throws {
        let cnHTML = """
        <div class="hd_prUS b_primtxt">美 [hə&#x27;loʊ]</div>
        <li><span class="pos">int.</span><span class="def">你好</span></li>
        """
        let transport = MockHTTPTransport { req in
            if req.url.host == "www.bing.com" {
                return HTTPResponse(statusCode: 200, body: Data("<html>No results found</html>".utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(cnHTML.utf8))
        }
        let client = DictionaryClient(transport: transport)
        let entry = try await client.lookup("hello")
        XCTAssertEqual(entry.word, "hello")
        XCTAssertEqual(entry.definitions.first?.meanings, ["你好"])
        XCTAssertEqual(transport.requests.map { $0.url.host }, ["www.bing.com", "cn.bing.com"])
    }

    func testDictionaryClientThrowsOnEmptyBothHosts() async {
        let transport = MockHTTPTransport { _ in
            HTTPResponse(statusCode: 200, body: Data("<html>empty</html>".utf8))
        }
        let client = DictionaryClient(transport: transport)
        do {
            _ = try await client.lookup("zzz")
            XCTFail("Expected DictionaryError")
        } catch let error as DictionaryError {
            XCTAssertTrue(error.message.contains(DictionaryClient.lookupFailed))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testDictionaryClientThrowsOnHTTPError() async {
        let transport = MockHTTPTransport { _ in HTTPResponse(statusCode: 503) }
        let client = DictionaryClient(transport: transport)
        do {
            _ = try await client.lookup("hello")
            XCTFail("Expected DictionaryError")
        } catch let error as DictionaryError {
            XCTAssertTrue(error.message.contains("HTTP 503"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - DictionaryService

    func testDictionaryServiceCachesBareKeyAndDoesNotCacheFailures() async throws {
        let html = """
        <li><span class="pos">adj.</span><span class="def">快速的</span></li>
        """
        let transport = MockHTTPTransport { req in
            if req.url.query?.contains("missing") == true {
                return HTTPResponse(statusCode: 200, body: Data("<html>empty</html>".utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(html.utf8))
        }
        let service = DictionaryService(repository: repo, client: DictionaryClient(transport: transport))

        let first = try await service.lookup("Quick ")
        XCTAssertEqual(first.definitions.first?.meanings, ["快速的"])
        // Bare lowercase key stored in dictionary_cache.
        XCTAssertNotNil(repo.dictionaryEntry("quick"))
        XCTAssertNil(repo.dictionaryEntry("bing:quick"))

        await service.clearMemory()
        let second = try await service.lookup("quick")
        XCTAssertEqual(second.definitions.first?.meanings, ["快速的"])
        XCTAssertEqual(transport.requests.count, 1)

        // Empty result must throw and not be cached.
        do {
            _ = try await service.lookup("missing")
            XCTFail("Expected error")
        } catch {}
        XCTAssertNil(repo.dictionaryEntry("missing"))
    }

    func testDictionaryServiceCoalescesConcurrentLookups() async throws {
        let html = #"<li><span class="pos">n.</span><span class="def">回声</span></li>"#
        let transport = MockHTTPTransport { _ in
            try? await Task.sleep(nanoseconds: 40_000_000)
            return HTTPResponse(statusCode: 200, body: Data(html.utf8))
        }
        let service = DictionaryService(repository: repo, client: DictionaryClient(transport: transport))

        async let a = service.lookup("echo")
        async let b = service.lookup("ECHO")
        let (ra, rb) = try await (a, b)
        XCTAssertEqual(ra.definitions.first?.meanings, ["回声"])
        XCTAssertEqual(rb.definitions.first?.meanings, ["回声"])
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testNormalizeWordTokenStripsDigitsAndSymbols() {
        XCTAssertEqual(normalizeWordToken("word123"), "word")
        XCTAssertEqual(normalizeWordToken("---"), "")
        XCTAssertEqual(normalizeWordToken("'''"), "")
        XCTAssertEqual(normalizeWordToken("co-op."), "co-op")
    }

    func testFindWordOccurrencesHyphenatedCompound() {
        let s = "My mother-in-law met another mother-in-law."
        let hits = findWordOccurrences(in: s, word: "mother-in-law")
        XCTAssertEqual(hits.count, 2)
        XCTAssertTrue(findWordOccurrences(in: s, word: "mother").isEmpty)
        XCTAssertTrue(findWordOccurrences(in: s, word: "law").isEmpty)
    }

    func testParseBingDictionaryBPronFallback() {
        let html = #"<span class="b_pron">[kæt]</span><span class="def">猫</span>"#
        let entry = parseBingDictionary(word: "cat", html: html)
        XCTAssertEqual(entry.phonetics, [DictionaryPhonetic(label: "", value: "kæt")])
        XCTAssertEqual(entry.pronunciation, "kæt")
        XCTAssertEqual(entry.definitions, [DictionaryDefinition(pos: "", meanings: ["猫"])])
    }

    func testParseBingDictionaryCapsExamplesAtFive() {
        var html = ""
        for i in 1...8 {
            html += #"<div class="sen_en">Example \#(i).</div><div class="sen_cn">例句 \#(i)。</div>"#
        }
        let entry = parseBingDictionary(word: "test", html: html)
        XCTAssertEqual(entry.examples.count, 5)
        XCTAssertEqual(entry.examples.last?.text, "Example 5.")
    }

    func testParseBingDictionaryAbsoluteAudioUrlKeptIntact() {
        let html = #"<a id="bigaud_us" data-mp3link="https://cdn.example/us.mp3"></a><span class="def">x</span>"#
        let entry = parseBingDictionary(word: "x", html: html)
        XCTAssertEqual(entry.usAudioUrl, "https://cdn.example/us.mp3")
        XCTAssertNil(entry.ukAudioUrl)
    }

    func testDictionaryServiceRefreshesExpiredCacheEntry() async throws {
        actor CallCounter {
            var count = 0
            func next() -> Int { count += 1; return count }
        }
        let counter = CallCounter()
        let transport = MockHTTPTransport { _ in
            let n = await counter.next()
            return HTTPResponse(statusCode: 200, body: Data(#"<li><span class="pos">n.</span><span class="def">第\#(n)次</span></li>"#.utf8))
        }
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        // Seed an expired entry (40 days old).
        repo.putDictionaryEntry(
            cacheKey: "stale",
            entryJson: DictionaryEntry(word: "stale", definitions: [DictionaryDefinition(pos: "n.", meanings: ["旧"])]).encode(),
            fetchedAtMs: Int((baseDate.addingTimeInterval(-40 * 86400).timeIntervalSince1970) * 1000)
        )
        let service = DictionaryService(
            repository: repo,
            client: DictionaryClient(transport: transport),
            clock: { baseDate }
        )
        let refreshed = try await service.lookup("stale")
        XCTAssertEqual(refreshed.definitions.first?.meanings, ["第1次"])
        XCTAssertEqual(transport.requests.count, 1)
    }
}
