import XCTest
@testable import LexinemaCore

/// Device identity / telemetry / reveal tests.
final class ServicesTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = try TestSupport.makeTempDirectory("lexinema_services_tests")
    }

    override func tearDownWithError() throws {
        TestSupport.remove(dir)
    }

    private func makeStore(_ initial: [String: Any] = [:]) async -> (SettingsStore, MemoryPrefsBackend) {
        let backend = MemoryPrefsBackend(initial)
        let store = SettingsStore(backend: backend, secrets: SecureStore(backend: MemoryKeychainBackend()))
        await store.load()
        return (store, backend)
    }

    // MARK: DeviceIdentityStore

    func testDeviceIdentityGenerates24CharAndPersists() async {
        let (store, backend) = await makeStore()
        let identity = DeviceIdentityStore(settings: store)
        let first = await identity.ensure()
        XCTAssertEqual(first.count, 24)
        let regex = try! NSRegularExpression(pattern: #"^[A-Za-z0-9_-]{24}$"#)
        let ns = first as NSString
        XCTAssertNotNil(regex.firstMatch(in: first, range: NSRange(location: 0, length: ns.length)), first)
        XCTAssertEqual(backend.values[SettingsStore.keyDeviceIdentity] as? String, first)
        let again = await identity.ensure()
        XCTAssertEqual(again, first, "idempotent")
    }

    func testDeviceIdentityGeneratorIsInjectable() async {
        let (store, _) = await makeStore()
        let identity = DeviceIdentityStore(settings: store, generator: { "fixed-identity-value-1234" })
        do { let __lhs = await identity.ensure(); let __rhs = "fixed-identity-value-1234"; XCTAssertEqual(__lhs, __rhs) }
        // Original sample is 24 chars in the same alphabet.
        XCTAssertEqual("oeKxUluVXXxL1ZOrTuxB1QmQ".count, DeviceIdentityStore.length)
    }

    func testDeviceIdentityGenerateIsAlphabetOnly() {
        var rng = TestSupport.SeededRNG(seed: 42)
        let generated = DeviceIdentityStore.generate(using: rng)
        XCTAssertEqual(generated.count, 24)
        let alphabet = Set(DeviceIdentityStore.alphabet)
        XCTAssertTrue(generated.allSatisfy { alphabet.contains($0) })
    }

    // MARK: TelemetryService

    func testTelemetryInstallIdShapeAndOncePerDayBudget() async {
        let (store, _) = await makeStore()
        let service = TelemetryService(settings: store)
        let day = LocalDate(2026, 10, 16, 9, 30)
        await service.initialize(now: { day.date })
        let id = try! XCTUnwrap(store.telemetryInstallId)
        let regex = try! NSRegularExpression(pattern: #"^[A-Za-z0-9]{8}-[A-Za-z0-9]{6}-[A-Za-z0-9]{6}$"#)
        let ns = id as NSString
        XCTAssertNotNil(regex.firstMatch(in: id, range: NSRange(location: 0, length: ns.length)), id)
        XCTAssertEqual(store.telemetryLastPingDay, "2026-10-16")

        // Same day again: unchanged.
        await service.initialize(now: { LocalDate(2026, 10, 16, 23, 0).date })
        XCTAssertEqual(store.telemetryLastPingDay, "2026-10-16")

        // Next day: new ping day, same install id.
        await service.initialize(now: { LocalDate(2026, 10, 17, 0, 5).date })
        XCTAssertEqual(store.telemetryLastPingDay, "2026-10-17")
        XCTAssertEqual(store.telemetryInstallId, id)
    }

    func testTelemetryDisabledStillGeneratesInstallIdButNoPingDay() async {
        let (store, _) = await makeStore([SettingsStore.keyTelemetryEnabled: false])
        let service = TelemetryService(settings: store)
        await service.initialize(now: { LocalDate(2026, 10, 16, 9, 30).date })
        XCTAssertNotNil(store.telemetryInstallId)
        XCTAssertNil(store.telemetryLastPingDay)
    }

    func testTelemetryInstallIdGeneratorIsInjectableAndDeterministic() {
        let rngA = TestSupport.SeededRNG(seed: 7)
        let rngB = TestSupport.SeededRNG(seed: 7)
        let a = TelemetryService.generateInstallId(using: rngA)
        let b = TelemetryService.generateInstallId(using: rngB)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.replacingOccurrences(of: "-", with: "").count, 20)
    }

    func testTelemetryFormatDayZeroPads() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = calendar.date(from: DateComponents(year: 2026, month: 1, day: 2))!
        XCTAssertEqual(TelemetryService.formatDay(date), "2026-01-02")
    }

    // MARK: RevealInFileManager

    func testRevealCallsInjectedAction() {
        let revealed = HitCounter()
        let log = AppLog(sink: LogFileSink(directory: dir.appendingPathComponent("logs"), clock: { TestSupport.fixedDate() }), clock: { TestSupport.fixedDate() })
        let reveal = RevealInFileManager(log: log, reveal: { url in
            revealed.increment()
            return url.path == "/tmp/movie.mkv"
        })
        reveal.reveal("/tmp/movie.mkv")
        XCTAssertEqual(revealed.count, 1)
        let text = (try? String(contentsOf: dir.appendingPathComponent("logs/lexinema-2026-10-16.log"), encoding: .utf8)) ?? ""
        XCTAssertFalse(text.contains("Failed to reveal file"))
    }

    func testRevealFailureLogsTheContractLine() {
        let log = AppLog(sink: LogFileSink(directory: dir.appendingPathComponent("logs"), clock: { TestSupport.fixedDate() }), clock: { TestSupport.fixedDate() })
        let reveal = RevealInFileManager(log: log, reveal: { _ in false })
        reveal.reveal("/tmp/missing.mkv")
        let text = (try? String(contentsOf: dir.appendingPathComponent("logs/lexinema-2026-10-16.log"), encoding: .utf8)) ?? ""
        XCTAssertTrue(text.contains("WARN  [lexinema.reveal] Failed to reveal file"))
    }
}

/// Local calendar date helper (avoids the DST edge cases of constructing UTC dates).
struct LocalDate {
    let date: Date

    init(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
}
