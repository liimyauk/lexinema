import XCTest
@testable import LexinemaCore

/// Records how many requests the stub answered; shared between the test and
/// the @Sendable stub closure.
// 2026-10-15T01:12:08.588896Z — the original's measured lastCheck instant.
let fixedNow: Date = Date(timeIntervalSince1970: 1_792_026_728.588896)

final class HitCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

/// Minimal URLSession stub: `URLProtocol` subclass serving scripted responses.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    struct Stub: Sendable {
        var status: Int = 200
        var body: Data = Data()
        var headers: [String: String] = [:]
        var error: URLError?
    }

    /// Handler runs per request; return the stub for that URL.
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> Stub)?
    nonisolated(unsafe) static var recorded: [URLRequest] = []
    private static let lock = NSLock()

    static func install() {
        URLProtocol.registerClass(MockURLProtocol.self)
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler: (@Sendable (URLRequest) -> Stub)? = {
            Self.lock.lock()
            defer { Self.lock.unlock() }
            return Self.handler
        }()
        Self.lock.lock()
        Self.recorded.append(request)
        Self.lock.unlock()
        let stub = handler?(request) ?? Stub()
        if let error = stub.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "about:blank")!,
            statusCode: stub.status,
            httpVersion: "HTTP/1.1",
            headerFields: stub.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// UpdateService state machine tests (feed → phase transitions → Sparkle keys).
final class UpdateServiceTests: XCTestCase {
    private var dir: URL!

    private var logURL: URL {
        dir.appendingPathComponent("logs")
    }

    override func setUpWithError() throws {
        dir = try TestSupport.makeTempDirectory("lexinema_update_tests")
        MockURLProtocol.install()
        MockURLProtocol.recorded = []
        MockURLProtocol.handler = { _ in MockURLProtocol.Stub() }
    }

    override func tearDownWithError() throws {
        MockURLProtocol.handler = nil
        // Runs after the test body; the log assertions read the file first.
        try? FileManager.default.removeItem(at: dir)
    }

    private func now() -> Date { fixedNow }

    private func makeSettings() async -> SettingsStore {
        let store = SettingsStore(backend: MemoryPrefsBackend(), secrets: SecureStore(backend: MemoryKeychainBackend()))
        await store.load()
        return store
    }

    private func logText() -> String {
        LogFixtures.text(inLogsOf: dir)
    }

    private func makeLog() -> AppLog {
        AppLog(
            sink: LogFileSink(directory: dir.appendingPathComponent("logs"), clock: { fixedNow }),
            clock: { fixedNow }
        )
    }

    private func feedStub(tag: String = "v1.0.0", assets: [[String: Any]]? = nil, error: URLError? = nil) -> (@Sendable (URLRequest) -> MockURLProtocol.Stub) {
        let payload: [String: Any] = [
            "tag_name": tag,
            "body": "notes",
            "assets": assets ?? [],
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload)
        return { request in
            if let error { return MockURLProtocol.Stub(error: error) }
            return MockURLProtocol.Stub(status: 200, body: data, headers: ["Content-Type": "application/json"])
        }
    }

    // MARK: Initialisation

    func testInitializeFromUnsupportedLocationLogsTwoContractLinesAndWritesSparkleDefaults() async {
            let settings = await makeSettings()
        let service = UpdateService(
            settings: settings,
            log: makeLog(),
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Users/x/Lexinema.app/Contents/MacOS/Lexinema",
            now: { fixedNow },
            random: { 12345 }
        )
        await service.initialize()
        let lines = logText().trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2, "lines=\(lines)")
        XCTAssertTrue(lines.first?.contains("[lexinema.update] Update phase idle -> unsupported error=location") ?? false)
        XCTAssertTrue(lines.dropFirst().first?.contains("[lexinema.update] Current version 1.0.0 build=1") ?? false)
        XCTAssertEqual(service.phase, .unsupported)
        XCTAssertEqual(service.phaseError, "location")

        XCTAssertEqual(settings.suHasLaunchedBefore, true)
        XCTAssertEqual(settings.suEnableAutomaticChecks, false) // mirrors autoCheck default
        XCTAssertEqual(settings.suSendProfileInfo, false)
        XCTAssertEqual(settings.suUpdateGroupIdentifier, 12345)
        XCTAssertNil(settings.updatesLastCheck)
        XCTAssertNil(settings.suLastCheckTime)
    }

    func testInitializeFromApplicationsOnlyLogsCurrentVersion() async {
            let settings = await makeSettings()
        let service = UpdateService(
            settings: settings,
            log: makeLog(),
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            now: { fixedNow }
        )
        await service.initialize()
        let lines = logText().trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 1, "lines=\(lines)")
        XCTAssertTrue(lines.first?.contains("[lexinema.update] Current version 1.0.0 build=1") ?? false)
        XCTAssertEqual(service.phase, .idle)
        XCTAssertNil(service.phaseError)
    }

    func testSparkleKeysAreWrittenOnlyOnce() async {
            let settings = await makeSettings()
        let service = UpdateService(
            settings: settings,
            log: makeLog(),
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            now: { fixedNow },
            random: { 777 }
        )
        await service.initialize()
        let first = settings.suUpdateGroupIdentifier
        await service.initialize()
        XCTAssertEqual(settings.suUpdateGroupIdentifier, first)
        XCTAssertEqual(logText().components(separatedBy: "Current version").count - 1, 2)

        // A second service instance sees the launched-before marker and leaves the id alone.
        let second = UpdateService(
            settings: settings,
            log: makeLog(),
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            now: { fixedNow },
            random: { 888 }
        )
        await second.initialize()
        XCTAssertEqual(settings.suUpdateGroupIdentifier, first)
    }

    // MARK: Checking

    func testCheckUpToDateWritesBothLastCheckKeysAtTheSameInstant() async {
            let settings = await makeSettings()
        MockURLProtocol.handler = feedStub(tag: "v1.0.0")
        let service = UpdateService(
            settings: settings,
            log: makeLog(),
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            now: { fixedNow }
        )
        let outcome = await service.checkForUpdates()
        XCTAssertEqual(outcome, .upToDate)
        XCTAssertEqual(service.phase, .upToDate)
        XCTAssertEqual(settings.raw(SettingsStore.keyUpdatesLastCheck) as? String, "2026-10-15T01:12:08.588896Z")
        XCTAssertEqual(settings.raw(SettingsStore.keySuLastCheckTime) as? String, "2026-10-15 01:12:08 +0000")

        let lines = logText().trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2, "lines=\(lines)")
        XCTAssertTrue(lines.first?.contains("Update phase idle -> checking") ?? false)
        XCTAssertTrue(lines.dropFirst().first?.contains("Update phase checking -> upToDate") ?? false)
        // The User-Agent header is the contract one.
        XCTAssertEqual(MockURLProtocol.recorded.first?.value(forHTTPHeaderField: "User-Agent"), "Lexinema/1.0.0")
    }

    func testCheckNewerVersionGoesAvailableWithBuildTag() async {
            let settings = await makeSettings()
        MockURLProtocol.handler = feedStub(tag: "v1.2.0")
        let service = UpdateService(
            settings: settings,
            log: makeLog(),
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            now: { fixedNow }
        )
        let outcome = await service.checkForUpdates()
        XCTAssertEqual(outcome, .available)
        XCTAssertEqual(service.phase, .available)
        XCTAssertEqual(service.latestVersion, "v1.2.0")
        let availableText = logText()
        let availableLines = availableText.split(separator: "\n").map(String.init)
        XCTAssertTrue(availableText.contains("Update phase checking -> available build=0 delta=false"), "LOG=[" + availableLines.joined(separator: " || ") + "]")
    }

    func testCheckNetworkFailureGoesErrorAndStillRecordsLastCheck() async {
            let settings = await makeSettings()
        MockURLProtocol.handler = feedStub(error: URLError(.cannotConnectToHost))
        let service = UpdateService(
            settings: settings,
            log: makeLog(),
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            now: { fixedNow }
        )
        let outcome = await service.checkForUpdates()
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(service.phase, .error)
        XCTAssertEqual(service.phaseError, "network")
        XCTAssertNotNil(settings.updatesLastCheck)
        XCTAssertTrue(logText().contains("Update phase checking -> error error=network"))
    }

    func testNon200ResponseIsAlsoANetworkError() async {
            let settings = await makeSettings()
        MockURLProtocol.handler = { _ in MockURLProtocol.Stub(status: 503) }
        let service = UpdateService(
            settings: settings,
            log: makeLog(),
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            now: { fixedNow }
        )
        let outcome = await service.checkForUpdates()
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(service.phase, .error)
    }

    func testAutoCheckOnlyWhenEnabledAndDueAndIndependentOfLocation() async {
            let settings = await makeSettings()
        let hits = HitCounter()
        MockURLProtocol.handler = { request in
            hits.increment()
            let payload = try! JSONSerialization.data(withJSONObject: ["tag_name": "v1.0.0"])
            return MockURLProtocol.Stub(status: 200, body: payload)
        }

        // Switch off: no check.
        let off = UpdateService(
            settings: settings,
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            now: { fixedNow }
        )
        await off.initialize()
        XCTAssertEqual(hits.count, 0)

        // Switch on + never checked + unsupported location: still checks.
        await settings.setUpdatesAutoCheck(true)
        let on = UpdateService(
            settings: settings,
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Users/x/Lexinema.app/Contents/MacOS/Lexinema",
            now: { fixedNow }
        )
        await on.initialize()
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(hits.count, 1)

        // Checked and within 24h: no second check.
        let again = UpdateService(
            settings: settings,
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            now: { fixedNow }
        )
        await again.initialize()
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(hits.count, 1)
    }

    func testSetAutoCheckMirrorsSparkleKey() async {
        let settings = await makeSettings()
        let service = UpdateService(settings: settings, client: MockURLProtocol.makeSession())
        await service.setAutoCheck(true)
        XCTAssertTrue(settings.updatesAutoCheck)
        XCTAssertEqual(settings.suEnableAutomaticChecks, true)
        await service.setAutoCheck(false)
        XCTAssertFalse(settings.updatesAutoCheck)
        XCTAssertEqual(settings.suEnableAutomaticChecks, false)
    }

    // MARK: Download / install

    func testDownloadStreamsToStagingAndReachesReadyToInstall() async {
            let settings = await makeSettings()
        let staging = dir.appendingPathComponent("staging")
        let payload = Data([1, 2, 3, 4, 5, 6, 7, 8])
        let feedBody = try! JSONSerialization.data(withJSONObject: [
            "tag_name": "v1.1.0+3",
            "assets": [
                ["name": "Lexinema-macos.dmg", "browser_download_url": "https://example.com/Lexinema-macos.dmg", "size": payload.count],
                ["name": "Lexinema-windows.dmg", "browser_download_url": "https://example.com/win.dmg", "size": 1],
            ],
        ])
        MockURLProtocol.handler = { request in
            if request.url?.absoluteString.contains("api.github.com") == true {
                return MockURLProtocol.Stub(status: 200, body: feedBody)
            }
            return MockURLProtocol.Stub(status: 200, body: payload)
        }
        let service = UpdateService(
            settings: settings,
            log: makeLog(),
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            stagingDirOverride: staging.path,
            now: { fixedNow }
        )
        let outcome = await service.checkForUpdates()
        XCTAssertEqual(outcome, .available)
        XCTAssertEqual(service.asset?.name, "Lexinema-macos.dmg")
        let ok = await service.downloadUpdate()
        XCTAssertTrue(ok)
        XCTAssertEqual(service.phase, .readyToInstall)
        XCTAssertEqual(service.downloadedBytes, 8)
        XCTAssertEqual(service.totalBytes, 8)
        let staged = staging.appendingPathComponent("lexinema-3.dmg")
        XCTAssertEqual(try? Data(contentsOf: staged), payload)
        let text = logText()
        XCTAssertTrue(text.contains("Update phase checking -> available build=3 delta=false"))
        XCTAssertTrue(text.contains("Update phase available -> downloading build=3 delta=false bytes=0/8"))
        XCTAssertTrue(text.contains("Update phase downloading -> verifying"))
        XCTAssertTrue(text.contains("Update phase verifying -> readyToInstall"))
    }

    func testDownloadSizeMismatchFailsWithNetworkError() async {
            let settings = await makeSettings()
        let staging = dir.appendingPathComponent("staging")
        let feedBody = try! JSONSerialization.data(withJSONObject: [
            "tag_name": "v1.1.0",
            "assets": [["name": "Lexinema-macos.dmg", "browser_download_url": "https://example.com/a.dmg", "size": 100]],
        ])
        MockURLProtocol.handler = { request in
            if request.url?.absoluteString.contains("api.github.com") == true {
                return MockURLProtocol.Stub(status: 200, body: feedBody)
            }
            return MockURLProtocol.Stub(status: 200, body: Data([1, 2, 3]))
        }
        let service = UpdateService(
            settings: settings,
            log: makeLog(),
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            stagingDirOverride: staging.path,
            now: { fixedNow }
        )
        let outcome = await service.checkForUpdates()
        XCTAssertEqual(outcome, .available)
        let downloadOK = await service.downloadUpdate()
        XCTAssertFalse(downloadOK)
        XCTAssertEqual(service.phase, .error)
        XCTAssertEqual(service.phaseError, "network")
        XCTAssertNotNil(service.downloadError)
    }

    func testInstallTransitionsToReconstructingAndPersistsPendingBuild() async {
            let settings = await makeSettings()
        let feedBody = try! JSONSerialization.data(withJSONObject: ["tag_name": "v1.1.1+7"])
        MockURLProtocol.handler = { _ in MockURLProtocol.Stub(status: 200, body: feedBody) }
        let relaunched = HitCounter()
        let service = UpdateService(
            settings: settings,
            log: makeLog(),
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            relaunch: { relaunched.increment() },
            now: { fixedNow }
        )
        let outcome = await service.checkForUpdates()
        XCTAssertEqual(outcome, .available)
        await service.installUpdate()
        XCTAssertEqual(relaunched.count, 1)
        XCTAssertEqual(service.phase, .reconstructing)
        XCTAssertEqual(settings.updatesPendingBuild, "7")
        let text = logText()
        XCTAssertTrue(text.contains("Update phase available -> preparingToRestart build=7 delta=false"))
        XCTAssertTrue(text.contains("Update phase preparingToRestart -> installing build=7 delta=false"))
        XCTAssertTrue(text.contains("Update phase installing -> reconstructing build=7 delta=false"))
    }

    func testInstallWithoutUpdateIsANoOp() async {
        let settings = await makeSettings()
        let relaunched = HitCounter()
        let service = UpdateService(
            settings: settings,
            client: MockURLProtocol.makeSession(),
            relaunch: { relaunched.increment() }
        )
        await service.installUpdate()
        XCTAssertEqual(relaunched.count, 0)
        XCTAssertEqual(service.phase, .idle)
    }

    func testPendingBuildClearsOnNextLaunchWithInstalledLine() async {
            let settings = await makeSettings()
        await settings.setUpdatesPendingBuild("42")
        let service = UpdateService(
            settings: settings,
            log: makeLog(),
            client: MockURLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            now: { fixedNow }
        )
        await service.initialize()
        XCTAssertNil(settings.updatesPendingBuild)
        let lines = logText().trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2, "lines=\(lines)")
        XCTAssertTrue(lines.first?.contains("Update phase idle -> idle lastInstallation=installed") ?? false)
        XCTAssertTrue(lines.dropFirst().first?.contains("Current version 1.0.0 build=1") ?? false)
    }

    // MARK: Version comparison

    func testIsNewerSemanticCompare() {
        XCTAssertTrue(UpdateService.isNewer("v1.2.0", current: "1.0.0"))
        XCTAssertFalse(UpdateService.isNewer("1.0.0", current: "1.0.0"))
        XCTAssertFalse(UpdateService.isNewer("v0.9", current: "1.0.0"))
        XCTAssertFalse(UpdateService.isNewer("1.0", current: "1.0.0"))
        XCTAssertTrue(UpdateService.isNewer("1.0.0.1", current: "1.0.0"))
        XCTAssertTrue(UpdateService.isNewer("2.0", current: "1.9.9"))
        XCTAssertTrue(UpdateService.isNewer("beta", current: "1.0.0"))
        XCTAssertFalse(UpdateService.isNewer("", current: "1.0.0"))
    }

    func testLocationSupported() {
        let supported = UpdateService(
            settings: SettingsStore(backend: MemoryPrefsBackend()),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema"
        )
        XCTAssertTrue(supported.locationSupported)
        let unsupported = UpdateService(
            settings: SettingsStore(backend: MemoryPrefsBackend()),
            bundlePath: "/Users/x/Lexinema.app/Contents/MacOS/Lexinema"
        )
        XCTAssertFalse(unsupported.locationSupported)
        let plainBinary = UpdateService(
            settings: SettingsStore(backend: MemoryPrefsBackend()),
            bundlePath: "/Applications/Lexinema"
        )
        XCTAssertFalse(plainBinary.locationSupported)
    }
}
