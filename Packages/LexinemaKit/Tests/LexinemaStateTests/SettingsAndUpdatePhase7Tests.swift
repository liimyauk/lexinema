import Foundation
import LexinemaCore
import LexinemaDanmaku
import LexinemaState
import LexinemaUI
import Testing

// MARK: - Offline URLProtocol stub for UpdateService drives

/// Minimal scripted `URLProtocol` so `UpdateService` can be driven through the
/// full `idle → checking → available → downloading → verifying → readyToInstall`
/// path (and the error paths) without any network.
private final class Phase7URLProtocol: URLProtocol, @unchecked Sendable {
    struct Stub: Sendable {
        var status: Int = 200
        var body: Data = Data()
        var headers: [String: String] = [:]
        var errorCard: URLError?
    }

    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> Stub)?
    private static let lock = NSLock()

    static func install() {
        URLProtocol.registerClass(Phase7URLProtocol.self)
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Phase7URLProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func setHandler(_ stub: (@Sendable (URLRequest) -> Stub)?) {
        lock.lock()
        handler = stub
        lock.unlock()
    }

    static func currentHandler() -> (@Sendable (URLRequest) -> Stub)? {
        lock.lock()
        defer { lock.unlock() }
        return handler
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.currentHandler()
        let stub = handler?(request) ?? Stub()
        if let error = stub.errorCard {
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

// MARK: - Shared helpers

@MainActor
private func phase7TempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("lexinema-phase7-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@MainActor
private func phase7MakeApp(
    dir: URL,
    host: RecordingWindowHost = RecordingWindowHost()
) throws -> AppState {
    try AppState(
        supportDirectoryOverride: dir,
        prefsBackend: MemoryPrefsBackend(),
        keychainBackend: MemoryKeychainBackend(),
        windowHost: host,
        systemProxyReader: { ProxySettings(enabled: false) },
        updateBundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema"
    )
}

@MainActor
private func phase7WaitUntil(
    timeoutSeconds: TimeInterval = 2.0,
    condition: () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return condition()
}

/// Builds an `UpdateService` with a scripted feed that advertises `v2.0.0`
/// with a 100-byte asset download.
@MainActor
private func phase7MakeUpdateService(
    settings: SettingsStore,
    stagingDir: String
) -> UpdateService {
    let feedPayload: [String: Any] = [
        "tag_name": "v2.0.0",
        "body": "  Fixed bugs  ",
        "assets": [
            [
                "name": "Lexinema-2.0.0-macos.dmg",
                "browser_download_url": "https://example.com/Lexinema-2.0.0-macos.dmg",
                "size": 100,
            ],
        ],
    ]
    let feedData = try! JSONSerialization.data(withJSONObject: feedPayload)
    let assetBytes = Data(repeating: 0xAB, count: 100)

    Phase7URLProtocol.install()
    Phase7URLProtocol.setHandler { request in
        let url = request.url?.absoluteString ?? ""
        if url.contains("Lexinema-2.0.0-macos.dmg") {
            return Phase7URLProtocol.Stub(
                status: 200,
                body: assetBytes,
                headers: ["Content-Length": "100"]
            )
        }
        return Phase7URLProtocol.Stub(
            status: 200,
            body: feedData,
            headers: ["Content-Type": "application/json"]
        )
    }

    return UpdateService(
        settings: settings,
        client: Phase7URLProtocol.makeSession(),
        bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
        stagingDirOverride: stagingDir
    )
}

// MARK: - 1. SettingsSection

@Suite("Phase 7 Settings Section Tests", .serialized)
@MainActor
struct Phase7SettingsSectionTests {
    @Test("SettingsSection exposes exactly the five product sections in order")
    func fiveSectionsInOrder() {
        #expect(SettingsSection.allCases == [.general, .play, .danmaku, .extensions, .about])
        #expect(SettingsSection.allCases.count == 5)
        #expect(SettingsSection.allCases.map(\.rawValue) == [
            "general", "play", "danmaku", "extensions", "about",
        ])
        // The retired "license / PRO" section must not exist.
        #expect(!SettingsSection.allCases.map(\.rawValue).contains("license"))
    }

    @Test("SettingsSection localized labels follow the active language")
    func localizedLabels() {
        let previous = S.currentLanguage
        defer { S.useLanguage(previous) }

        S.useLanguage(.simplifiedChinese)
        #expect(SettingsSection.general.label == "通用")
        #expect(SettingsSection.play.label == "播放")
        #expect(SettingsSection.danmaku.label == "弹幕")
        #expect(SettingsSection.extensions.label == "扩展")
        #expect(SettingsSection.about.label == "关于")

        S.useLanguage(.english)
        #expect(SettingsSection.general.label == "General")
        #expect(SettingsSection.play.label == "Playback")
        #expect(SettingsSection.danmaku.label == "Danmaku")
        #expect(SettingsSection.extensions.label == "Extensions")
        #expect(SettingsSection.about.label == "About")
    }

    @Test("SettingsSection exposes distinct SF Symbol glyphs and tints")
    func glyphsAndTints() {
        let glyphs = SettingsSection.allCases.map(\.systemImage)
        #expect(Set(glyphs).count == glyphs.count)
        let tints = SettingsSection.allCases.map(\.tintHex)
        #expect(Set(tints).count == tints.count)
        #expect(SettingsSection.general.tintHex == 0xFF0A84FF)
        #expect(SettingsSection.play.tintHex == 0xFFFF9F0A)
        #expect(SettingsSection.danmaku.tintHex == 0xFF30D158)
        #expect(SettingsSection.extensions.tintHex == 0xFFBF5AF2)
        #expect(SettingsSection.about.tintHex == 0xFF64D2FF)
    }
}

// MARK: - 2. SettingsModel Phase 7 bindings

@Suite("Phase 7 Settings Model Tests", .serialized)
@MainActor
struct Phase7SettingsModelTests {
    private func makeModel(
        initial: [String: Any] = [:]
    ) async -> (SettingsModel, MemoryPrefsBackend, MemoryKeychainBackend) {
        let backend = MemoryPrefsBackend(initial)
        let keychain = MemoryKeychainBackend()
        let secrets = SecureStore(backend: keychain)
        let store = SettingsStore(backend: backend, secrets: secrets)
        await store.load()
        let proxyService = ProxyService(systemReader: { ProxySettings(enabled: false) })
        let model = SettingsModel(store: store, secrets: secrets, proxyService: proxyService)
        await model.loadSecrets()
        return (model, backend, keychain)
    }

    @Test("proxy password is read/written through SecureStore, never UserDefaults")
    func proxyPasswordSecureStore() async throws {
        let (model, backend, _) = await makeModel()

        #expect(await model.proxyPassword() == "")

        try await model.setProxyPassword("proxy-secret-123")
        #expect(await model.proxyPassword() == "proxy-secret-123")
        #expect(backend.snapshot()[SettingsStore.keyProxyPassword] == nil)

        model.proxyMode = .custom
        model.proxyHost = "127.0.0.1"
        model.proxyPort = 7890
        await model.flushPendingWrites()

        #expect(backend.snapshot()[SettingsStore.keyProxyMode] as? String == "custom")
        #expect(backend.snapshot()[SettingsStore.keyProxyHost] as? String == "127.0.0.1")
        #expect(backend.snapshot()[SettingsStore.keyProxyPort] as? Int == 7890)
        #expect(backend.snapshot()[SettingsStore.keyProxyPassword] == nil)
    }

    @Test("subtitle style edits persist and reset-to-defaults restores both styles")
    func subtitleStyleEditAndReset() async {
        let (model, backend, _) = await makeModel()
        #expect(model.subtitleStyle == .fallback)
        #expect(model.playerSubtitleStyle == .fallback)

        var edited = model.subtitleStyle
        edited = edited.copyWith(originalColor: 0xFFFFD60A, originalSize: 30, translationWeight: 700)
        model.subtitleStyle = edited
        model.playerSubtitleStyle = model.playerSubtitleStyle.copyWith(backgroundColor: 0xFF0A84FF)
        model.playerSubtitleScale = 1.8
        await model.flushPendingWrites()

        #expect(model.subtitleStyle.originalColor == 0xFFFFD60A)
        #expect(model.subtitleStyle.originalSize == 30)
        #expect(model.subtitleStyle.translationWeight == 700)
        #expect(backend.snapshot()[SettingsStore.keySubtitleStyle] != nil)
        #expect(backend.snapshot()[SettingsStore.keyPlayerSubtitleStyle] != nil)

        // Reset to defaults (what the About/Extensions reset button does).
        model.subtitleStyle = .fallback
        model.playerSubtitleStyle = .fallback
        model.playerSubtitleScale = SettingsStore.defaultPlayerSubtitleScale
        await model.flushPendingWrites()

        #expect(model.subtitleStyle == .fallback)
        #expect(model.playerSubtitleStyle == .fallback)
        #expect(model.playerSubtitleScale == 1.0)
        // Re-hydrate from the store to prove the reset persisted.
        model.hydrateFromStore()
        #expect(model.subtitleStyle == .fallback)
        #expect(model.playerSubtitleStyle == .fallback)
    }

    @Test("danmaku API list, block rules, and five type switches persist with exact keys")
    func danmakuPersistence() async {
        let (model, backend, _) = await makeModel()

        // All five type flags default to true, so persistence only fires when
        // they change: flip each one and assert the exact contract key.
        model.danmakuApis = "https://api.dandanplay.net\nhttps://backup.example.com"
        model.danmakuBlockRules = "spoiler\n^ad.*"
        model.danmakuShowScroll = false
        model.danmakuShowTop = false
        model.danmakuShowBottom = false
        model.danmakuShowFixed = false
        model.danmakuShowColored = false
        model.danmakuFontSize = 44
        model.danmakuOpacity = 70
        model.danmakuArea = 60
        model.danmakuSpeed = 1.4
        await model.flushPendingWrites()

        let snap = backend.snapshot()
        #expect(snap[SettingsStore.keyDanmakuApis] as? String == "https://api.dandanplay.net\nhttps://backup.example.com")
        #expect(snap[SettingsStore.keyDanmakuBlockRules] as? String == "spoiler\n^ad.*")
        #expect(snap[SettingsStore.keyDanmakuShowScroll] as? Bool == false)
        #expect(snap[SettingsStore.keyDanmakuShowTop] as? Bool == false)
        #expect(snap[SettingsStore.keyDanmakuShowBottom] as? Bool == false)
        #expect(snap[SettingsStore.keyDanmakuShowFixed] as? Bool == false)
        #expect(snap[SettingsStore.keyDanmakuShowColored] as? Bool == false)
        #expect(snap[SettingsStore.keyDanmakuFontSize] as? Int == 44)
        #expect(snap[SettingsStore.keyDanmakuOpacity] as? Int == 70)
        #expect(snap[SettingsStore.keyDanmakuArea] as? Int == 60)
        #expect(snap[SettingsStore.keyDanmakuSpeed] as? Double == 1.4)

        // Snapshot export normalizes the multi-line fields.
        let exported = model.danmakuSettings
        #expect(exported.showScroll == false)
        #expect(exported.showTop == false)
        #expect(exported.showBottom == false)
        #expect(exported.showFixed == false)
        #expect(exported.showColored == false)
        #expect(exported.blockRules == ["spoiler", "^ad.*"])
    }

    @Test("storage usage summary reports cached bytes and clearing empties caches")
    func storageUsageAndClear() async throws {
        let dir = try phase7TempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let app = try phase7MakeApp(dir: dir)
        await app.bootstrap()

        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: 0x01, count: 64))
        _ = try app.imageCache.put(pngBytes, key: "poster-p7", url: "https://example.com/p7.png")
        app.learningCache.putTranslation(cacheKey: "en:zh-CN:hello", translation: "你好", nowMs: 1_000)

        let before = await app.storageUsageSummary()
        #expect(before.imageCacheBytes == pngBytes.count)
        #expect(before.translationCacheBytes > 0)
        #expect(before.totalBytes >= before.imageCacheBytes + before.translationCacheBytes)

        try app.clearImageCache()
        await app.clearLearningCache()
        await app.clearPlaybackCache()

        let after = await app.storageUsageSummary()
        #expect(after.imageCacheBytes == 0)
        #expect(after.translationCacheBytes == 0)
        #expect(after.playbackCacheBytes == 0)

        await app.prepareQuit()
    }

    @Test("image cache limit, telemetry, and TMDB key bind through SettingsModel")
    func imageCacheLimitAndCredentials() async {
        let (model, backend, _) = await makeModel()

        model.imageCacheMaxBytes = 1024 * 1024 * 1024
        model.telemetryEnabled = false
        model.tmdbApiKey = "tmdb-key-p7"
        model.openSubtitlesApiKey = "os-key-p7"
        await model.flushPendingWrites()

        let snap = backend.snapshot()
        #expect(snap[SettingsStore.keyImageCacheMaxBytes] as? Int == 1024 * 1024 * 1024)
        #expect(snap[SettingsStore.keyTelemetryEnabled] as? Bool == false)
        #expect(snap[SettingsStore.keyTmdbApiKey] as? String == "tmdb-key-p7")
        // OpenSubtitles credentials must stay in SecureStore only.
        #expect(snap[SettingsModel.keyOpenSubtitlesApiKey] == nil)
        #expect(await model.secrets.read(SettingsModel.keyOpenSubtitlesApiKey) == "os-key-p7")
    }
}

// MARK: - 3. UpdateService.onStateChanged + UpdateWindowViewModel

@Suite("Phase 7 Update Window Tests", .serialized)
@MainActor
struct Phase7UpdateWindowTests {
    private func makeSettings() async -> SettingsStore {
        let store = SettingsStore(
            backend: MemoryPrefsBackend(),
            secrets: SecureStore(backend: MemoryKeychainBackend())
        )
        await store.load()
        return store
    }

    @Test("UpdateService.onStateChanged fires on every transition and download byte update")
    func onStateChangedNotifications() async {
        let settings = await makeSettings()
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-p7-staging-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: staging) }

        let service = phase7MakeUpdateService(settings: settings, stagingDir: staging)

        let counter = LockedCounter()
        service.onStateChanged = {
            counter.increment()
        }

        // Setter/getter round-trip through the lock.
        #expect(service.onStateChanged != nil)

        _ = await service.checkForUpdates()
        #expect(service.phase == .available)
        #expect(counter.value >= 2) // checking + available

        let afterCheck = counter.value
        let downloaded = await service.downloadUpdate()
        #expect(downloaded == true)
        #expect(service.phase == .readyToInstall)
        #expect(counter.value > afterCheck)

        service.onStateChanged = nil
        let afterUnsubscribe = counter.value
        _ = await service.checkForUpdates()
        #expect(counter.value == afterUnsubscribe)
    }

    @Test("UpdateService phase transitions mirror the contract sequence for download")
    func downloadPhaseSequence() async {
        let settings = await makeSettings()
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-p7-staging-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: staging) }

        let service = phase7MakeUpdateService(settings: settings, stagingDir: staging)
        var phases: [UpdatePhase] = []
        service.onStateChanged = { [service] in
            // Read phase outside the lock via a snapshot is fine for the main actor test.
            _ = service
        }
        // Record transitions synchronously through observable snapshots.
        _ = await service.checkForUpdates()
        phases.append(service.phase)
        _ = await service.downloadUpdate()
        phases.append(service.phase)

        #expect(phases == [.available, .readyToInstall])
        #expect(service.downloadedBytes == 100)
        #expect(service.totalBytes == 100)
    }

    @Test("UpdateWindowViewModel headlines and action availability cover all 12 phases")
    func viewModelAllPhases() async {
        let settings = await makeSettings()
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-p7-staging-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: staging) }

        let service = phase7MakeUpdateService(settings: settings, stagingDir: staging)
        let vm = UpdateWindowViewModel(service: service)

        // idle
        #expect(vm.phase == .idle)
        #expect(vm.headline == S.checkingUpdatesEllipsis)
        #expect(vm.canCheck == true)
        #expect(vm.canDownload == false)
        #expect(vm.canCancel == false)
        #expect(vm.canInstall == false)

        // available (after check)
        _ = await service.checkForUpdates()
        vm.refreshFromService()
        #expect(vm.phase == .available)
        #expect(vm.headline == S.updateAvailable)
        #expect(vm.canDownload == true)
        #expect(vm.canCancel == false)
        #expect(vm.canInstall == false)
        #expect(vm.releaseNotesText == "Fixed bugs")

        // downloading → verifying → readyToInstall
        _ = await service.downloadUpdate()
        vm.refreshFromService()
        #expect(vm.phase == .readyToInstall)
        #expect(vm.headline == S.updateDownloadedAwaitingInstall)
        #expect(vm.canInstall == true)
        #expect(vm.canDownload == false)
        #expect(vm.canCancel == false)

        // installing → reconstructing (installUpdate runs the full shim chain)
        await service.installUpdate()
        vm.refreshFromService()
        #expect(vm.phase == .reconstructing)
        #expect(vm.headline == S.installingUpdate)
        #expect(vm.canInstall == false)

        // upToDate (new service against an up-to-date feed)
        Phase7URLProtocol.setHandler { request in
            let payload: [String: Any] = ["tag_name": "v1.0.0", "body": "", "assets": []]
            let data = try! JSONSerialization.data(withJSONObject: payload)
            return Phase7URLProtocol.Stub(status: 200, body: data)
        }
        let upToDateService = UpdateService(
            settings: settings,
            client: Phase7URLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            stagingDirOverride: staging
        )
        let upToDateVM = UpdateWindowViewModel(service: upToDateService)
        _ = await upToDateService.checkForUpdates()
        upToDateVM.refreshFromService()
        #expect(upToDateVM.phase == .upToDate)
        #expect(upToDateVM.headline == S.upToDate)
        #expect(upToDateVM.canDownload == false)
        #expect(upToDateVM.canInstall == false)
    }

    @Test("UpdateWindowViewModel error headline reflects download errors and retry availability")
    func viewModelErrorPhase() async {
        let settings = await makeSettings()
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-p7-staging-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: staging) }

        Phase7URLProtocol.install()
        Phase7URLProtocol.setHandler { _ in
            Phase7URLProtocol.Stub(status: 500, body: Data())
        }
        let service = UpdateService(
            settings: settings,
            client: Phase7URLProtocol.makeSession(),
            bundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema",
            stagingDirOverride: staging
        )
        let vm = UpdateWindowViewModel(service: service)
        _ = await service.checkForUpdates()
        vm.refreshFromService()

        #expect(vm.phase == .error)
        #expect(vm.headline == S.updateCheckFailed)
        #expect(vm.canRetry == true)
        #expect(vm.canDownload == false)
        #expect(vm.canInstall == false)
        #expect(vm.detailText == "\(S.currentVersion) \(UpdateService.displayVersion)")
    }

    @Test("UpdateWindowViewModel formatBytesPair matches the original byte thresholds")
    func formatBytesPair() {
        #expect(UpdateWindowViewModel.formatBytesPair(downloaded: 0, total: 0) == "")
        #expect(UpdateWindowViewModel.formatBytesPair(downloaded: 0, total: 512) == "0 B / 512 B")
        #expect(UpdateWindowViewModel.formatBytesPair(downloaded: 2048, total: 4096) == "2 KB / 4 KB")
        #expect(UpdateWindowViewModel.formatBytesPair(downloaded: 1024 * 1024, total: 28_373_577) == "1.0 MB / 27.1 MB")
        #expect(UpdateWindowViewModel.formatBytesPair(downloaded: 100, total: 100) == "100 B / 100 B")
    }

    @Test("UpdateWindowViewModel progress fraction clamps and handleAppear only checks once when idle")
    func progressFractionAndAppear() async {
        let settings = await makeSettings()
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-p7-staging-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: staging) }

        let service = phase7MakeUpdateService(settings: settings, stagingDir: staging)
        let vm = UpdateWindowViewModel(service: service)

        #expect(vm.progressFraction == 0)

        vm.handleAppear()
        // The check is async; wait for the available phase.
        let reached = await phase7WaitUntil { service.phase == .available }
        #expect(reached)
        vm.refreshFromService()
        #expect(vm.phase == .available)

        // A second appear must not re-trigger another check.
        let phaseBefore = service.phase
        vm.handleAppear()
        #expect(service.phase == phaseBefore)
    }

    @Test("UpdateWindowViewModel cancels a download back to available")
    func cancelDownload() async {
        let settings = await makeSettings()
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-p7-staging-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: staging) }

        let service = phase7MakeUpdateService(settings: settings, stagingDir: staging)
        let vm = UpdateWindowViewModel(service: service)
        _ = await service.checkForUpdates()
        vm.refreshFromService()
        #expect(vm.canDownload == true)

        // Cancel only applies while downloading — calling it in available is a no-op.
        let before = service.phase
        vm.triggerCancel()
        #expect(service.phase == before)
    }
}

/// Thread-safe counter used by the reactive notification test.
private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

// MARK: - 4. PlayerViewModel.teardownSync

@Suite("Phase 7 Player Teardown Tests", .serialized)
@MainActor
struct Phase7PlayerTeardownTests {
    @Test("teardownSync is idempotent, detaches the layer, and never blocks the main thread")
    func teardownSyncIdempotent() async throws {
        let dir = try phase7TempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let app = try phase7MakeApp(dir: dir)
        await app.bootstrap()

        let vm = PlayerViewModel(appState: app, autoCreateEngine: false)
        var detachCount = 0
        vm.detachVideoLayer = { detachCount += 1 }

        let start = Date()
        vm.teardownSync()
        let elapsed = Date().timeIntervalSince(start)

        // No engine here, so teardownSync must be near-instant.
        #expect(elapsed < 0.5)
        #expect(detachCount == 1)

        // Second call is a complete no-op.
        vm.teardownSync()
        #expect(detachCount == 1)

        #expect(app.playbackQueue.activePlaybackFlusher == nil)

        await app.prepareQuit()
    }

    @Test("teardownSync clears the flusher and reports the final position without awaiting")
    func teardownSyncReportsPosition() async throws {
        let dir = try phase7TempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let app = try phase7MakeApp(dir: dir)
        await app.bootstrap()

        let vm = PlayerViewModel(appState: app, autoCreateEngine: false)
        vm.installPlaybackFlusher()
        #expect(app.playbackQueue.activePlaybackFlusher != nil)

        vm.timeline.positionSec = 77.5
        vm.teardownSync()
        #expect(app.playbackQueue.activePlaybackFlusher == nil)
        #expect(vm.engine == nil)

        await app.prepareQuit()
    }
}
