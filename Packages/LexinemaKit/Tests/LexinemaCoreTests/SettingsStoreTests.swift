import XCTest
@testable import LexinemaCore

/// Settings contract: key names align with `contract/pref_keys.txt`, writes are
/// lazy, defaults match the measured defaults domain.
final class SettingsStoreTests: XCTestCase {
    private func makeStore(_ initial: [String: Any] = [:]) async -> (SettingsStore, MemoryPrefsBackend) {
        let backend = MemoryPrefsBackend(initial)
        let store = SettingsStore(backend: backend, secrets: SecureStore(backend: MemoryKeychainBackend()))
        await store.load()
        return (store, backend)
    }

    func testSettingsKeysCoverTheContractAfterStrippingExtractionNoise() throws {
        let contract = try Fixtures.text("Fixtures/contract/pref_keys.txt")
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("settings.") }
        XCTAssertEqual(contract.count, 45, "1.2.0 contract has 45 settings.* rows")
        for key in contract {
            let stripped = String(key.dropLast())
            XCTAssertTrue(
                SettingsStore.keys.contains(key) || SettingsStore.keys.contains(stripped),
                "preference key missing: \(key)"
            )
        }
        // 37 (1.0.0) + 3 (1.1.1) + 13 (danmaku) + 4 (1.2.0) = 57.
        XCTAssertEqual(SettingsStore.keys.count, 57)
        XCTAssertEqual(Set(SettingsStore.keys).count, SettingsStore.keys.count)
        for key in [
            "settings.danmaku.enabled", "settings.danmaku.apis", "settings.danmaku.blockRules",
            "settings.player.orientation", "settings.player.subtitleScale",
            "settings.player.introSkipMode", "settings.player.creditsSkipMode",
            "settings.player.showNetworkSpeed",
        ] {
            XCTAssertTrue(SettingsStore.keys.contains(key), key)
        }
    }

    func testTopLevelKeysAndSparkleKeysAreKnown() {
        for key in [
            "device.identity", "telemetry.installId", "telemetry.lastPingDay",
            "updates.autoCheck", "updates.autoDownload", "updates.allowSystemNetwork",
            "updates.lastCheck", "updates.pendingBuild", "updates.skippedBuild",
            "license.installation.v1",
        ] {
            XCTAssertTrue(SettingsStore.keys.contains(key), key)
        }
        XCTAssertEqual(MainWindowPlacement.key, "window.main.placement")
        XCTAssertEqual(SettingsStore.keyKeychainMigratedV2, "keychain.migrated.v2")
        XCTAssertEqual(SettingsStore.keyTmdbApiKey, "tmdb.apiKey")
        for key in SettingsStore.sparkleKeys {
            XCTAssertTrue(SettingsStore.allKeys.contains(key), key)
        }
        XCTAssertEqual(SettingsStore.keySuUpdateGroupIdentifier, "SUUpdateGroupIdentifier")
        // All 1.3.0 extension keys are in allKeys and not in the 57-key contract.
        for key in SettingsStore.extensionKeys {
            XCTAssertTrue(SettingsStore.allKeys.contains(key), key)
            XCTAssertFalse(SettingsStore.keys.contains(key), key)
        }
        XCTAssertEqual(SettingsStore.keyHomeLayout, "settings.home.layout")
        XCTAssertEqual(SettingsStore.keyShowServerCarousel, "settings.appearance.showServerCarousel")
        XCTAssertEqual(SettingsStore.keyKeychainMigratedV2, "keychain.migrated.v2")
    }

    func testReadsUseDefaultsAndWritesAreLazy() async throws {
        let (store, backend) = await makeStore()
        XCTAssertEqual(store.volume, 100.0)
        XCTAssertFalse(store.skipIntro)
        XCTAssertEqual(store.imageCacheMaxBytes, 512 * 1024 * 1024)
        XCTAssertTrue(store.telemetryEnabled)
        XCTAssertTrue(backend.values.isEmpty, "read-only access must not write")

        await store.setVolume(50)
        XCTAssertEqual(backend.values[SettingsStore.keyVolume] as? Int, 50)
        let writesAfterFirst = backend.writes.count
        await store.setVolume(50) // same value: no backend write
        XCTAssertEqual(backend.writes.count, writesAfterFirst)

        await store.setLearningEnabled(false)
        XCTAssertEqual(backend.values[SettingsStore.keyLearningEnabled] as? Bool, false)
        XCTAssertFalse(store.learningEnabled)

        await store.setImageCacheMaxBytes(1024)
        XCTAssertEqual(store.imageCacheMaxBytes, 1024)

        let lastCheck = Date(timeIntervalSince1970: 1_792_026_728.588)
        await store.setUpdatesLastCheck(lastCheck)
        let lastCheckText = try XCTUnwrap(store.raw(SettingsStore.keyUpdatesLastCheck) as? String)
        // ISO-8601 UTC with microseconds (microsecond precision comes from `Date`).
        XCTAssertTrue(lastCheckText.hasSuffix("Z"))
        XCTAssertEqual(lastCheckText.count, 27)
        XCTAssertEqual(store.updatesLastCheck?.timeIntervalSince1970 ?? 0, lastCheck.timeIntervalSince1970, accuracy: 0.0001)

        await store.setUpdatesPendingBuild("42")
        XCTAssertEqual(store.updatesPendingBuild, "42")
        await store.setUpdatesPendingBuild(nil)
        XCTAssertNil(store.updatesPendingBuild)
        XCTAssertFalse(backend.values.keys.contains(SettingsStore.keyUpdatesPendingBuild))
    }

    func testDefaultsMatchTheMeasuredDefaultsDomain() async {
        let (store, _) = await makeStore()
        XCTAssertEqual(store.uiLanguage, .system)
        XCTAssertEqual(store.language, "system")
        XCTAssertEqual(store.uiThemeMode, .system)
        XCTAssertEqual(store.uiAccentColor, .blue)
        XCTAssertEqual(store.cacheMode, "followLearning")
        XCTAssertEqual(store.cacheModeValue, .followLearning)
        XCTAssertEqual(store.playbackMode, "sequential")
        XCTAssertEqual(store.translationLanguage, "zh-CN")
        XCTAssertEqual(store.preferredSubtitleLanguageValue, .auto)
        XCTAssertEqual(store.subtitleStyleValue, SubtitleStyle.fallback)
        XCTAssertEqual(store.interfaceStyle, .liquidGlass)
        XCTAssertTrue(store.showServerCarousel)
        XCTAssertEqual(store.sidebarWidth, 220.0)
        XCTAssertTrue(store.rememberSpeed)
        XCTAssertEqual(store.playbackSpeed, 1.0)
        XCTAssertTrue(store.dragToMoveWindow)
        XCTAssertFalse(store.playerAlwaysOnTop)
        XCTAssertEqual(store.homeScope, "all")
        XCTAssertEqual(store.homeLayout, .defaults)
        XCTAssertEqual(store.danmakuFontSize, 25)
        XCTAssertEqual(store.danmakuOpacity, 100)
        XCTAssertEqual(store.danmakuArea, 100)
        XCTAssertEqual(store.danmakuSpeed, 1.0)
        XCTAssertTrue(store.danmakuEnabled)
        XCTAssertTrue(store.danmakuShowScroll)
        XCTAssertEqual(store.introSkipMode, .never)
        XCTAssertEqual(store.creditsSkipMode, .never)
    }

    func testEnumSettingsWriteWireValues() async {
        let (store, backend) = await makeStore()
        await store.setUiThemeMode(.dark)
        await store.setUiLanguage(.simplifiedChinese)
        await store.setUiAccentColor(.purple)
        await store.setPreferredSubtitleLanguageValue(.english)
        await store.setCacheModeValue(.followLearning)
        await store.setPlaybackModeValue(.listLoop)
        await store.setInterfaceStyle(.frostedGlass)

        XCTAssertEqual(backend.values[SettingsStore.keyThemeMode] as? String, "dark")
        XCTAssertEqual(backend.values[SettingsStore.keyLanguage] as? String, "zh-CN")
        XCTAssertEqual(backend.values[SettingsStore.keyAccentColor] as? String, "purple")
        XCTAssertEqual(backend.values[SettingsStore.keyPreferredSubtitleLanguage] as? String, "en")
        XCTAssertEqual(backend.values[SettingsStore.keyCacheMode] as? String, "followLearning")
        XCTAssertEqual(backend.values[SettingsStore.keyPlaybackMode] as? String, "repeatAll")
        XCTAssertEqual(backend.values[SettingsStore.keyInterfaceStyle] as? String, "frostedGlass")
        XCTAssertEqual(store.playbackModeValue, .listLoop)
    }

    func testPlaybackModeLegacyWireValuesAreReadButNewWritesUseMeasuredWire() async {
        let (store, _) = await makeStore([SettingsStore.keyPlaybackMode: "singleLoop"])
        XCTAssertEqual(store.playbackMode, "singleLoop")
        XCTAssertEqual(store.playbackModeValue, .singleLoop)
        await store.setPlaybackModeValue(.singleOnce)
        XCTAssertEqual(store.raw(SettingsStore.keyPlaybackMode) as? String, "single")
    }

    func testUnknownEnumValuesAreKeptVerbatim() async {
        let (store, _) = await makeStore([
            SettingsStore.keyThemeMode: "solarized",
            SettingsStore.keyLanguage: "fr",
            SettingsStore.keyAccentColor: "magenta",
            SettingsStore.keyCacheMode: "turbo",
        ])
        XCTAssertEqual(store.themeMode, "solarized")
        XCTAssertEqual(store.uiThemeMode, .system)
        XCTAssertEqual(store.language, "fr")
        XCTAssertEqual(store.accentColor, "magenta")
        XCTAssertEqual(store.cacheMode, "turbo")
        XCTAssertEqual(store.uiAccentColor, .blue)
    }

    func testSubtitleStyleIsSingleJsonKeyWithFixedOrder() async {
        let (store, backend) = await makeStore()
        await store.setSubtitleStyleValue(SubtitleStyle.fallback)
        XCTAssertEqual(
            backend.values[SettingsStore.keySubtitleStyle] as? String,
            "{\"originalColor\":4292401368,\"originalSize\":20,\"originalWeight\":400,"
                + "\"translationColor\":4294967295,\"translationSize\":23,\"translationWeight\":500,"
                + "\"backgroundColor\":4278190080,\"backgroundOpacity\":0.55}"
        )
        XCTAssertEqual(store.subtitleStyleValue, SubtitleStyle.fallback)
        await store.setSubtitleStyleValue(store.subtitleStyleValue.copyWith(translationSize: 26))
        XCTAssertEqual(store.subtitleStyleValue.translationSize, 26)
        await store.resetSubtitleStyle()
        XCTAssertEqual(store.subtitleStyleValue, SubtitleStyle.fallback)
    }

    func testPlayerSubtitleStyleAndScale() async {
        let (store, _) = await makeStore()
        XCTAssertEqual(store.playerSubtitleScale, 1.0)
        await store.setPlayerSubtitleScale(1.5)
        XCTAssertEqual(store.playerSubtitleScale, 1.5)
        await store.setPlayerSubtitleScale(9)
        XCTAssertEqual(store.playerSubtitleScale, 2.0)
        await store.setPlayerSubtitleScale(0.1)
        XCTAssertEqual(store.playerSubtitleScale, 0.5)

        XCTAssertEqual(store.playerSubtitleStyleValue, .fallback)
        await store.setPlayerSubtitleStyleValue(PlayerSubtitleStyle.fallback.copyWith(fontColor: 0xFFFFD60A))
        XCTAssertEqual(store.playerSubtitleStyleValue.fontColor, 0xFFFFD60A)
        XCTAssertTrue(store.playerSubtitleStyle.hasPrefix("{"))
        await store.resetPlayerSubtitleStyle()
        XCTAssertEqual(store.playerSubtitleStyleValue, .fallback)
    }

    func testTypeToleranceReadsLegacyPlistShapes() async {
        let (store, _) = await makeStore([
            SettingsStore.keySkipIntro: 1,
            SettingsStore.keyVolume: 0.8,
            SettingsStore.keyProxyPort: "7890",
            SettingsStore.keyTelemetryEnabled: 0,
        ])
        XCTAssertTrue(store.skipIntro)
        XCTAssertEqual(store.volume, 0.8)
        XCTAssertEqual(store.proxyPort, 7890)
        XCTAssertFalse(store.telemetryEnabled)
    }

    func testLoadKeepsUnknownKeysForDiffing() async {
        let (store, _) = await makeStore([
            "SUHasLaunchedBefore": 1,
            "window.main.placement": "{\"version\":1}",
        ])
        XCTAssertEqual(store.raw("SUHasLaunchedBefore") as? Int, 1)
        XCTAssertEqual(store.rawValues.count, 2)
    }

    func testDanmakuClampAndDefaults() async {
        let (store, _) = await makeStore()
        await store.setDanmakuFontSize(999)
        XCTAssertEqual(store.danmakuFontSize, 72)
        await store.setDanmakuFontSize(1)
        XCTAssertEqual(store.danmakuFontSize, 12)
        await store.setDanmakuOpacity(-5)
        XCTAssertEqual(store.danmakuOpacity, 0)
        await store.setDanmakuArea(5)
        XCTAssertEqual(store.danmakuArea, 25)
        await store.setDanmakuSpeed(9)
        XCTAssertEqual(store.danmakuSpeed, 2.0)
        await store.setDanmakuSpeed(0.1)
        XCTAssertEqual(store.danmakuSpeed, 0.5)
        await store.setDanmakuConversion(true)
        XCTAssertTrue(store.danmakuConversion)
        await store.setDanmakuBlockRules("spoiler\n/foo/")
        XCTAssertEqual(store.danmakuBlockRules, "spoiler\n/foo/")
        await store.setDanmakuApis("https://api.dandanplay.net")
        XCTAssertEqual(store.danmakuApis, "https://api.dandanplay.net")
    }

    func testSkipModePersistsEnumNameAndIgnoresLegacyBool() async {
        let (store, backend) = await makeStore([SettingsStore.keySkipIntro: true])
        XCTAssertEqual(store.introSkipMode, .never, "the 1.0.0 bool is deliberately ignored")
        await store.setIntroSkipMode(.ask)
        XCTAssertEqual(backend.values[SettingsStore.keyIntroSkipMode] as? String, "ask")
        XCTAssertEqual(store.introSkipMode, .ask)
        await store.setCreditsSkipMode(.countdown)
        XCTAssertEqual(store.creditsSkipMode, .countdown)
        await store.setShowNetworkSpeed(false)
        XCTAssertFalse(store.showNetworkSpeed)
    }

    func testProxyModeWritesModeAndLegacyEnabled() async {
        let (store, backend) = await makeStore()
        await store.setProxyMode(.custom)
        XCTAssertEqual(backend.values[SettingsStore.keyProxyMode] as? String, "custom")
        XCTAssertEqual(backend.values[SettingsStore.keyProxyEnabled] as? Bool, true)
        XCTAssertEqual(store.proxyMode, .custom)
        await store.setProxyMode(.off)
        XCTAssertEqual(store.proxyMode, .off)
        XCTAssertEqual(backend.values[SettingsStore.keyProxyEnabled] as? Bool, false)
        await store.setProxyMode(.system)
        XCTAssertEqual(store.proxyMode, .system)
        // Legacy upgrade: no mode key, enabled=1 → custom.
        let (legacy, _) = await makeStore([SettingsStore.keyProxyEnabled: true])
        XCTAssertEqual(legacy.proxyMode, .custom)
    }

    func testProxyPasswordGoesThroughSecureStore() async throws {
        let keychain = MemoryKeychainBackend()
        let store = SettingsStore(backend: MemoryPrefsBackend(), secrets: SecureStore(backend: keychain))
        await store.load()
        let empty = await store.proxyPassword()
        XCTAssertEqual(empty, "")
        try await store.setProxyPassword("s3cret值")
        let saved = await store.proxyPassword()
        XCTAssertEqual(saved, "s3cret值")
        // Stored under service lexinema-desktop / account lexinema-v1.settings.proxy.password
        XCTAssertNotNil(keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.settings.proxy.password"))
        try await store.setProxyPassword("")
        let cleared = await store.proxyPassword()
        XCTAssertEqual(cleared, "")
        XCTAssertNil(keychain.rawValue(service: "lexinema-desktop", account: "lexinema-v1.settings.proxy.password"))
    }

    func testSearchHistoryDedupOrderLimitAndClear() async {
        let (store, _) = await makeStore()
        for i in 1...25 {
            await store.addSearchHistory("term-\(i)")
        }
        XCTAssertEqual(store.searchHistory.count, 20)
        XCTAssertEqual(store.searchHistory.first, "term-25")
        await store.addSearchHistory("term-10")
        XCTAssertEqual(store.searchHistory.first, "term-10")
        await store.addSearchHistory("   ")
        XCTAssertEqual(store.searchHistory.first, "term-10")
        await store.removeSearchHistory("term-10")
        XCTAssertFalse(store.searchHistory.contains("term-10"))
        await store.clearSearchHistory()
        XCTAssertEqual(store.searchHistory, [])
        XCTAssertEqual(store.raw(SettingsStore.keySearchHistory) as? String, "[]")
    }

    func testSidebarWidthAndPlaybackSpeedClamp() async {
        let (store, _) = await makeStore()
        await store.setSidebarWidth(999)
        XCTAssertEqual(store.sidebarWidth, 340.0)
        await store.setSidebarWidth(50)
        XCTAssertEqual(store.sidebarWidth, 170.0)
        await store.setPlaybackSpeed(3.75)
        XCTAssertEqual(store.playbackSpeed, 3.75)
        await store.setPlaybackSpeed(9.0)
        XCTAssertEqual(store.playbackSpeed, 4.0)
        await store.setPlaybackSpeed(0.1)
        XCTAssertEqual(store.playbackSpeed, 0.5)
    }

    func testShowServerCarouselMirrorsHomeLayoutHeroSource() async {
        let (store, _) = await makeStore()
        XCTAssertEqual(store.homeLayout, .defaults)
        await store.setHomeScope("srv-1")
        XCTAssertEqual(store.homeScope, "srv-1")

        let offCfg = HomeLayoutConfig.defaults.copyWith(heroSource: .off, libraryStyle: .cards)
        await store.setHomeLayout(offCfg)
        XCTAssertFalse(store.showServerCarousel)
        XCTAssertEqual(store.homeLayout.heroSource, .off)
        XCTAssertEqual(store.homeLayout.libraryStyle, .cards)

        // Re-enabling the carousel from settings flips heroSource back to featured.
        await store.setShowServerCarousel(true)
        XCTAssertEqual(store.homeLayout.heroSource, .featured)
        // Disabling it from settings flips heroSource to off.
        await store.setShowServerCarousel(false)
        XCTAssertEqual(store.homeLayout.heroSource, .off)
        // And the derived homeLayout hides the hero even if the stored layout disagrees.
        let (raw, _) = await makeStore([
            SettingsStore.keyHomeLayout: HomeLayoutConfig.defaults.encode(),
            SettingsStore.keyShowServerCarousel: false,
        ])
        XCTAssertEqual(raw.homeLayout.heroSource, .off)
        XCTAssertFalse(raw.homeLayout.isSectionVisible(.collections) == false)
    }

    func testSetShowServerCarouselWithoutLayoutWritesNothingElse() async {
        let (store, backend) = await makeStore()
        await store.setShowServerCarousel(false)
        XCTAssertEqual(backend.values[SettingsStore.keyShowServerCarousel] as? Bool, false)
        XCTAssertNil(backend.values[SettingsStore.keyHomeLayout])
    }

    func testSparkleKeysAndBoolCoercion() async {
        let (store, _) = await makeStore([
            SettingsStore.keySuHasLaunchedBefore: 1,
            SettingsStore.keySuEnableAutomaticChecks: "true",
            SettingsStore.keySuSendProfileInfo: "0",
            SettingsStore.keySuUpdateGroupIdentifier: 853856695,
            SettingsStore.keySuLastCheckTime: "2026-10-15 01:12:08 +0000",
        ])
        XCTAssertEqual(store.suHasLaunchedBefore, true)
        XCTAssertEqual(store.suEnableAutomaticChecks, true)
        XCTAssertEqual(store.suSendProfileInfo, false)
        XCTAssertEqual(store.suUpdateGroupIdentifier, 853856695)
        // Sparkle's `SULastCheckTime` is UTC: `2026-10-15 01:12:08 +0000`
        // corresponds to Unix 1_792_026_728; the fixture above is seeded with
        // exactly that string (the original's measured value).
        let sparkleDate = Date(timeIntervalSince1970: 1_792_026_728)
        XCTAssertEqual(store.suLastCheckTime, sparkleDate)
        XCTAssertEqual(
            SettingsStore.sparkleDate(Date(timeIntervalSince1970: 1_792_026_728.588896)),
            "2026-10-15 01:12:08 +0000"
        )

        await store.setSuLastCheckTime(Date(timeIntervalSince1970: 1_792_026_728.588896))
        XCTAssertEqual(store.raw(SettingsStore.keySuLastCheckTime) as? String, "2026-10-15 01:12:08 +0000")
        XCTAssertEqual(store.suLastCheckTime?.timeIntervalSince1970 ?? 0, 1_792_026_728, accuracy: 0.001)
    }

    func testTmxApiKeyAndEmptyStringOptionals() async {
        let (store, backend) = await makeStore()
        XCTAssertNil(store.tmdbApiKey)
        await store.setTmdbApiKey("abc")
        XCTAssertEqual(store.tmdbApiKey, "abc")
        await store.setTmdbApiKey("")
        XCTAssertNil(store.tmdbApiKey)
        XCTAssertFalse(backend.values.keys.contains(SettingsStore.keyTmdbApiKey))

        XCTAssertNil(store.deviceIdentity)
        XCTAssertNil(store.telemetryInstallId)
        XCTAssertNil(store.updatesPendingBuild)
        XCTAssertNil(store.updatesSkippedBuild)
        XCTAssertNil(store.licenseInstallation)
        await store.setDeviceIdentity("abc")
        XCTAssertEqual(store.deviceIdentity, "abc")
    }

    func testRemoveValueSkipsWhenAbsent() async {
        let (store, backend) = await makeStore()
        await store.removeValue(SettingsStore.keyVolume)
        XCTAssertTrue(backend.removals.isEmpty)
        await store.setVolume(30)
        await store.removeValue(SettingsStore.keyVolume)
        XCTAssertEqual(backend.removals, [SettingsStore.keyVolume])
        XCTAssertEqual(store.volume, 100.0)
    }

    func testSyncForwardsToBackend() async {
        let (store, backend) = await makeStore()
        await store.sync()
        XCTAssertEqual(backend.syncCount, 1)
    }

    func testIsNativeFalseForMemoryBackend() async {
        let (store, _) = await makeStore()
        XCTAssertFalse(store.isNative)
    }
}

/// UserDefaults-backed backend tests live in their own class so the shared
/// domain is isolated behind a dedicated suite.
final class UserDefaultsPrefsBackendTests: XCTestCase {
    private var domain: String!

    override func setUpWithError() throws {
        domain = "app.lexinema.tests.\(UUID().uuidString)"
        UserDefaults().removePersistentDomain(forName: domain)
    }

    override func tearDownWithError() throws {
        UserDefaults().removePersistentDomain(forName: domain)
    }

    func testWritesAndReadsBareKeysInTheDomain() async {
        let backend = UserDefaultsPrefsBackend(domain: domain)
        await backend.write("settings.player.volume", 42)
        var all = await backend.loadAll()
        XCTAssertEqual(all["settings.player.volume"] as? Int, 42)
        await backend.write("settings.player.volume", nil)
        all = await backend.loadAll()
        XCTAssertNil(all["settings.player.volume"])
        await backend.write("device.identity", "abc")
        var keys = await backend.keys()
        XCTAssertTrue(keys.contains("device.identity"))
        await backend.remove("device.identity")
        keys = await backend.keys()
        XCTAssertFalse(keys.contains("device.identity"))
        await backend.sync()
    }

    func testDefaultDomainUsesTheAppBundleAndNeverLeaksGlobalSystemKeys() async throws {
        // With `domain == nil` the backend targets the app's own bundle domain
        // (the Runner's `ownDomain()` / `defaults read <bundle id>` isolation),
        // NOT `UserDefaults.standard.dictionaryRepresentation()`, which merges
        // NSGlobalDomain / NSArgumentDomain system keys.
        let backend = UserDefaultsPrefsBackend()
        let target = try XCTUnwrap(
            backend.targetDomain,
            "tests are hosted by an xctest bundle with a bundle identifier"
        )
        XCTAssertEqual(target, Bundle.main.bundleIdentifier)

        // Seed a value in the app domain via the backend and verify the raw
        // `dictionaryRepresentation` (the global merged view) is a strict superset
        // — i.e. it really does carry keys outside our domain.
        let probeKey = "lexinema.tests.domain.probe.\(UUID().uuidString)"
        await backend.write(probeKey, "probe-value")
        defer { UserDefaults().removePersistentDomain(forName: target) }

        let merged = UserDefaults.standard.dictionaryRepresentation()
        XCTAssertGreaterThan(merged.count, 0)
        let isolated = await backend.loadAll()
        XCTAssertEqual(isolated[probeKey] as? String, "probe-value", "the app-domain value is visible")
        XCTAssertTrue(merged.keys.contains(probeKey))
        // Every key the backend reports belongs to the app domain, and none of
        // the system-domain keys that only exist in the merged view leak in.
        let systemOnlyKeys = Set(merged.keys).subtracting(Set(isolated.keys))
        XCTAssertFalse(systemOnlyKeys.isEmpty, "the merged view carries keys outside the app domain")
        for key in isolated.keys {
            XCTAssertFalse(key.hasPrefix("NSNavPanel"), "global system key leaked: \(key)")
            XCTAssertNotEqual(key, "AppleLanguages", "global system key leaked")
            XCTAssertNotEqual(key, "AppleLocale", "global system key leaked")
        }
        let keys = await backend.keys()
        XCTAssertTrue(keys.contains(probeKey))
        XCTAssertFalse(keys.contains("AppleLanguages"))
        XCTAssertFalse(keys.contains(where: { $0.hasPrefix("NSNavPanel") }))
    }

    func testExplicitDomainStillWorksAndReportsItsOwnKeys() async {
        let backend = UserDefaultsPrefsBackend(domain: domain)
        XCTAssertEqual(backend.targetDomain, domain)
        await backend.write("settings.player.volume", 7)
        let all = await backend.loadAll()
        XCTAssertEqual(all["settings.player.volume"] as? Int, 7)
        let keys = await backend.keys()
        XCTAssertEqual(keys, ["settings.player.volume"])
    }

    func testLegacyDomainMigrationCopiesOnlyMissingKeysAndIsIdempotent() async {
        let legacyDomain = "app.lexinema.tests.legacy.\(UUID().uuidString)"
        UserDefaults().removePersistentDomain(forName: legacyDomain)
        defer {
            UserDefaults().removePersistentDomain(forName: legacyDomain)
            UserDefaults().removePersistentDomain(forName: domain)
        }
        let legacy = UserDefaults(suiteName: legacyDomain)!
        legacy.set("legacy-value", forKey: "settings.player.cacheMode")
        legacy.set("legacy-only", forKey: "telemetry.lastPingDay")
        legacy.set("old", forKey: "settings.language")
        legacy.synchronize()

        let backend = UserDefaultsPrefsBackend(domain: domain)
        await backend.write("settings.language", "en")

        let migrated = backend.migrateLegacyPrefsIfNeeded(legacyDomain: legacyDomain)
        XCTAssertTrue(migrated)
        let all = await backend.loadAll()
        XCTAssertEqual(all["settings.language"] as? String, "en", "existing value wins")
        XCTAssertEqual(all["settings.player.cacheMode"] as? String, "legacy-value")
        XCTAssertEqual(all["telemetry.lastPingDay"] as? String, "legacy-only")
        XCTAssertEqual(all["lexinema.migrated.v1"] as? Bool, true)

        // The guard key makes the second call a no-op.
        XCTAssertFalse(backend.migrateLegacyPrefsIfNeeded(legacyDomain: legacyDomain))
    }
}

/// App-level contract checks that don't need a live backend.
final class SettingsStoreContractTests: XCTestCase {
    func testMainWindowPlacementRoundTripThroughStore() async {
        let backend = MemoryPrefsBackend()
        let store = SettingsStore(backend: backend, secrets: SecureStore(backend: MemoryKeychainBackend()))
        await store.load()
        let geometry = InMemoryWindowGeometry()
        let placement = MainWindowPlacement(settings: store, geometry: geometry)

        let captured = await placement.captureAndSave()
        XCTAssertNil(captured) // default geometry has no current placement
        let __v = await placement.read()
        XCTAssertNil(__v)

        await placement.save(WindowPlacement(x: 56, y: 426, width: 720, height: 520))
        XCTAssertEqual(
            backend.values[MainWindowPlacement.key] as? String,
            "{\"version\":1,\"x\":56.0,\"y\":426.0,\"width\":720.0,\"height\":520.0,\"scale\":1.0,\"state\":\"normal\"}"
        )
        let restored = await placement.restore()
        XCTAssertTrue(restored)
        XCTAssertEqual(geometry.appliedPlacements.last?.width, 720)

        let geometry2 = InMemoryWindowGeometry(current: WindowPlacement(x: 1, y: 2, width: 800, height: 600))
        let placement2 = MainWindowPlacement(settings: store, geometry: geometry2)
        let capturedAgain = await placement2.captureAndSave()
        XCTAssertNotNil(capturedAgain)
        let restoredWidth = await placement2.read()?.width
        XCTAssertEqual(restoredWidth, 800)
    }

    func testStoreLoadKeepsRawKeysAndIsLoaded() async {
        let backend = MemoryPrefsBackend(["custom.key": 1])
        let store = SettingsStore(backend: backend)
        XCTAssertFalse(store.isLoaded)
        await store.load()
        XCTAssertTrue(store.isLoaded)
        XCTAssertEqual(store.raw("custom.key") as? Int, 1)
        XCTAssertEqual(store.rawValues.count, 1)
    }
}
