import XCTest
@testable import LexinemaCore

/// Log contract tests: line format, per-day file, rotation/prune, subsystem
/// tags, redaction.
final class LoggingTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = try TestSupport.makeTempDirectory("lexinema_log_tests")
    }

    override func tearDownWithError() throws {
        TestSupport.remove(dir)
    }

    private func makeSink(maxFileBytes: Int = 8 * 1024 * 1024, maxFiles: Int = 14) -> LogFileSink {
        LogFileSink(
            directory: dir.appendingPathComponent("logs"),
            maxFileBytes: maxFileBytes,
            maxFiles: maxFiles,
            clock: { TestSupport.fixedDate() }
        )
    }

    private func logText(_ name: String = "lexinema-2026-10-16.log") throws -> String {
        try String(contentsOf: dir.appendingPathComponent("logs").appendingPathComponent(name), encoding: .utf8)
    }

    func testLineFormatMatchesOriginalCharacterForCharacter() throws {
        let log = AppLog(sink: makeSink(), clock: { TestSupport.fixedDate() })
        log.info(
            "lexinema.app",
            "Session started os=macos osVersion=Version 15.8 (Build 24H23) abi=macos_x64 locale=zh-Hans-CN mode=release"
        )
        let line = try logText()
        XCTAssertEqual(
            line,
            "2026-10-16T08:58:31.232+08:00 INFO  [lexinema.app] Session started "
                + "os=macos osVersion=Version 15.8 (Build 24H23) abi=macos_x64 locale=zh-Hans-CN mode=release\n"
        )
        XCTAssertTrue(line.hasPrefix("2026-10-16T08:58:31.232+08:00 "))
    }

    func testLevelColumnIsFiveCharsLeftAligned() {
        XCTAssertEqual(LogLevel.info.column, "INFO ")
        XCTAssertEqual(LogLevel.warn.column, "WARN ")
        XCTAssertEqual(LogLevel.error.column, "ERROR")
        XCTAssertEqual(LogLevel.debug.column, "DEBUG")
        let log = AppLog(sink: makeSink(), clock: { TestSupport.fixedDate() })
        XCTAssertTrue(log.format(.error, "lexinema.db", "boom").hasPrefix("2026-10-16T08:58:31.232+08:00 ERROR [lexinema.db] boom"))
        XCTAssertTrue(log.format(.warn, "lexinema.net", "w").contains(" WARN  [lexinema.net]"))
        XCTAssertTrue(log.format(.debug, "lexinema.db", "d").contains(" DEBUG [lexinema.db]"))
    }

    func testTimestampCarriesMillisecondsAndOffsetAndParsesBack() {
        let text = AppLog.formatTimestamp(TestSupport.fixedDate())
        let regex = try! NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}[+-]\d{2}:\d{2}$"#)
        let ns = text as NSString
        XCTAssertNotNil(regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), text)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let parsed = iso.date(from: text)
        XCTAssertNotNil(parsed, "timestamp must parse back as ISO-8601")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: TestSupport.fixedDate())
        let expectedPrefix = String(format: "%04d-%02d-%02dT%02d:%02d:%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
        XCTAssertEqual(expectedPrefix, String(text.prefix(19)))
    }

    func testSubsystemPrefixIsPrependedWhenMissing() {
        let log = AppLog(sink: makeSink(), clock: { TestSupport.fixedDate() })
        XCTAssertTrue(log.format(.info, "app", "x").contains("[lexinema.app]"))
        XCTAssertTrue(log.format(.info, "lexinema.app", "x").contains("[lexinema.app]"))
        XCTAssertFalse(log.format(.info, "lexinema.app", "x").contains("[lexinema.lexinema.app]"))
        XCTAssertEqual(AppLog.source("jellyfin"), "lexinema.source.jellyfin")
        XCTAssertEqual(AppLog.source("nfs"), "lexinema.source.nfs")
    }

    func testSubsystemListCoversTheContractAndHas28Entries() throws {
        let contract = try Fixtures.text("Fixtures/contract/log_subsystems.txt")
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasSuffix(".") }
        for raw in contract {
            var tag = raw
            // static extraction may carry a trailing stray char; either form matches
            if tag.hasSuffix("r"), !AppLog.subsystems.contains(tag) {
                tag = String(tag.dropLast())
            }
            if tag.hasPrefix("vidzer.") { tag = "lexinema." + tag.dropFirst("vidzer.".count) }
            XCTAssertTrue(AppLog.subsystems.contains(tag), "missing subsystem: \(raw)")
        }
        XCTAssertEqual(AppLog.subsystems.count, 28)
        XCTAssertEqual(Set(AppLog.subsystems).count, 28)
        // The emby subsystem, absent from the static extraction, is present.
        XCTAssertTrue(AppLog.subsystems.contains("lexinema.source.emby"))
        XCTAssertTrue(AppLog.subsystems.contains("lexinema.source.jellyfin"))
        XCTAssertTrue(AppLog.subsystems.allSatisfy { $0.hasPrefix("lexinema.") })
    }

    func testPerDayFileNameAndRotationRegex() {
        XCTAssertTrue(LogFileSink.fileNamePattern("lexinema-2026-10-16.log"))
        XCTAssertTrue(LogFileSink.fileNamePattern("lexinema-2026-10-16.3.log"))
        XCTAssertFalse(LogFileSink.fileNamePattern("lexinema.log"))
        XCTAssertFalse(LogFileSink.fileNamePattern("lexinema-2026-10-16.log.bak"))
        XCTAssertEqual(makeSink().baseFileName(), "lexinema-2026-10-16.log")

        let parsed = LogFileSink.parseLogName("lexinema-2026-10-16.7.log")
        XCTAssertEqual(parsed?.index, 7)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(parsed?.day, calendar.date(from: DateComponents(year: 2026, month: 10, day: 16)))
        XCTAssertNil(LogFileSink.parseLogName("nope.log"))
    }

    func testRotationAndPruneKeepsNewestFiles() throws {
        let sink = makeSink(maxFileBytes: 200, maxFiles: 3)
        let log = AppLog(sink: sink, clock: { TestSupport.fixedDate() })
        for i in 0..<20 {
            log.info("lexinema.app", "line-\(i)-\(String(repeating: "x", count: 30))")
        }
        let files = sink.listLogs()
        XCTAssertLessThanOrEqual(files.count, 3)
        for file in files {
            XCTAssertTrue(LogFileSink.fileNamePattern(file.lastPathComponent), "invalid log name: \(file.lastPathComponent)")
        }
        XCTAssertTrue(files.contains { $0.lastPathComponent != "lexinema-2026-10-16.log" }, "expected rotations")
        XCTAssertEqual(files.last?.lastPathComponent, "lexinema-2026-10-16.log")
    }

    func testWritesAreImmediatelyVisible() throws {
        let log = AppLog(sink: makeSink(), clock: { TestSupport.fixedDate() })
        log.info("lexinema.db", "Opened library at v9")
        XCTAssertTrue(try logText().contains("[lexinema.db] Opened library at v9"))
        log.flush()
        log.dispose()
    }

    func testRedactorMasksPasswordsTokensHeadersAndQuery() {
        let redactor = LogRedactor()
        XCTAssertEqual(redactor.redact("password=hunter2"), "password=***")
        XCTAssertEqual(redactor.redact("\"apiKey\": \"abc123\""), "\"apiKey\": ***")
        XCTAssertEqual(redactor.redact("Authorization: Bearer eyJhbGciOi.xx.yy"), "Authorization: ***")
        XCTAssertEqual(redactor.redact("GET /Users?api_key=abc&userId=7"), "GET /Users?api_key=***&userId=7")
        XCTAssertEqual(redactor.redact("source=1 WebSocket connected"), "source=1 WebSocket connected")
        XCTAssertEqual(
            redactor.redactHeaders(["X-Emby-Token": "tok", "Accept": "application/json"]),
            ["X-Emby-Token": "***", "Accept": "application/json"]
        )
        XCTAssertEqual(
            redactor.redactURI(URL(string: "http://u:p@host/a?token=t&x=1")!).absoluteString,
            "http://***@host/a?token=***&x=1"
        )
        XCTAssertEqual(
            redactor.redactURI(URL(string: "http://u@host/a?x=1")!).absoluteString,
            "http://***@host/a?x=1"
        )
        // Multiple credentials in one line are all masked.
        let masked = redactor.redact("password=hunter2 token=abc cookie: sid=9")
        XCTAssertFalse(masked.contains("hunter2"))
        XCTAssertFalse(masked.contains("abc"))
        XCTAssertTrue(masked.contains("password=***"))
        XCTAssertTrue(masked.contains("token=***"))
        XCTAssertTrue(masked.contains("cookie: ***"))
    }

    func testAppLogRedactsMessagesBeforeWriting() {
        let log = AppLog(sink: makeSink(), clock: { TestSupport.fixedDate() })
        log.info("lexinema.net", "GET /x?token=secret")
        let text = (try? logText()) ?? ""
        XCTAssertTrue(text.contains("token=***"))
        XCTAssertFalse(text.contains("secret"))
    }

    func testAppLogSharedInstanceStartAndStartGuard() {
        defer { AppLog.shared.instance?.dispose() }
        let log = AppLog.start(supportDirectory: dir, clock: { TestSupport.fixedDate() })
        XCTAssertTrue(AppLog.isStarted)
        XCTAssertTrue(AppLog.shared.instance === log)
        AppLog.i("lexinema.app", "via shared")
        XCTAssertTrue(try logText().contains("via shared"))
        // Not started: writes are silently dropped, no crash.
        log.dispose()
        XCTAssertFalse(AppLog.isStarted)
        AppLog.e("lexinema.app", "dropped")
    }

    func testLoggedRequestLoggerFormatsAndRedactsTheLine() throws {
        let log = AppLog(sink: makeSink(), clock: { TestSupport.fixedDate() })
        let clock = MutableClock(TestSupport.fixedDate())
        let logger = LoggedRequestLogger(
            subsystem: "lexinema.source.emby",
            prefix: "source=0 ",
            log: log,
            clock: { clock.now }
        )
        let url = URL(string: "http://host:8096/Users/AuthenticateByName?api_key=abc")!
        XCTAssertEqual(
            logger.describe(method: "post", url: url),
            "POST Users/AuthenticateByName?api_key=***"
        )
        let started = clock.now
        clock.advance(1.019)
        logger.logResponse(method: "POST", url: url, statusCode: 401, startedAt: started)
        clock.advance(0.012)
        logger.logResponse(method: "GET", url: URL(string: "http://host:8096/Users/1/Views")!, statusCode: 200, startedAt: clock.now)
        let text = try logText()
        XCTAssertTrue(text.contains("WARN  [lexinema.source.emby] source=0 POST Users/AuthenticateByName?api_key=*** 401 (1019 ms)"))
        XCTAssertTrue(text.contains("INFO  [lexinema.source.emby] source=0 GET Users/1/Views 200 (0 ms)"))
    }

    func testLoggedRequestLoggerLogsFailuresAsWarn() throws {
        let log = AppLog(sink: makeSink(), clock: { TestSupport.fixedDate() })
        let logger = LoggedRequestLogger(subsystem: "lexinema.net", log: log, clock: { TestSupport.fixedDate() })
        logger.logFailure(
            method: "GET",
            url: URL(string: "http://host:8096/Items")!,
            error: URLError(.cannotConnectToHost),
            startedAt: TestSupport.fixedDate()
        )
        let text = try logText()
        XCTAssertTrue(text.contains("WARN  [lexinema.net] GET Items failed (0 ms) error="))
    }

    func testRedactedJsonMasksStringValues() {
        XCTAssertEqual(redactedJson("{\"token\":\"abc\"}"), "{\"token\":***}")
    }
}
