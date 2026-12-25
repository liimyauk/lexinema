import Foundation
import LexinemaCore
import LexinemaDanmaku
import LexinemaState
import Testing

@Suite("SettingsModel Tests", .serialized)
@MainActor
struct SettingsModelTests {
    private func makeModel(
        initial: [String: Any] = [:],
        systemProxy: ProxySettings = ProxySettings(enabled: false)
    ) async -> (SettingsModel, MemoryPrefsBackend, MemoryKeychainBackend) {
        let backend = MemoryPrefsBackend(initial)
        let keychain = MemoryKeychainBackend()
        let secrets = SecureStore(backend: keychain)
        let store = SettingsStore(backend: backend, secrets: secrets)
        await store.load()
        let proxyService = ProxyService(systemReader: { systemProxy })
        let model = SettingsModel(store: store, secrets: secrets, proxyService: proxyService)
        await model.loadSecrets()
        return (model, backend, keychain)
    }

    @Test("hydrates defaults without issuing backend writes")
    func hydratesDefaultsLazily() async {
        let (_, backend, _) = await makeModel()
        #expect(backend.writes.isEmpty)
        #expect(backend.removals.isEmpty)
    }

    @Test("language change updates L10n table and triggers onLanguageChanged callback")
    func languageSwitchUpdatesL10nAndCallback() async {
        let (model, backend, _) = await makeModel()
        let previous = S.currentLanguage
        defer { S.useLanguage(previous) }

        var notified: [L10nLanguage] = []
        model.onLanguageChanged = { lang in
            notified.append(lang)
        }

        model.language = .english
        await model.flushPendingWrites()
        #expect(S.currentLanguage == .english)
        #expect(S.settings == "Settings")
        #expect(notified == [.english])
        #expect(backend.snapshot()[SettingsStore.keyLanguage] as? String == "en")

        model.language = .simplifiedChinese
        await model.flushPendingWrites()
        #expect(S.currentLanguage == .simplifiedChinese)
        #expect(S.settings == "设置")
        #expect(notified == [.english, .simplifiedChinese])
    }

    @Test("appearance, sidebar, and layout preferences persist with exact original contract keys")
    func appearanceAndSidebarPersistence() async {
        let (model, backend, _) = await makeModel(initial: [
            "server-sidebar-visible-legacy-srv": false,
            "file-source-sidebar-visible-legacy-file": "false",
        ])

        #expect(!model.isSourceVisibleInSidebar("legacy-srv", isServer: true))
        #expect(!model.isSourceVisibleInSidebar("legacy-file", isServer: false))

        model.themeMode = .light
        model.accentColor = .purple
        model.interfaceStyle = .frostedGlass
        model.sidebarWidth = 265
        model.sidebarCollapsed = true
        model.sidebarServersExpanded = false
        model.sidebarFilesExpanded = false
        model.setSourceVisibleInSidebar("src-1", isServer: true, visible: false)
        model.setSourceVisibleInSidebar("file-1", isServer: false, visible: false)
        model.pinnedServerSourceId = "src-2"
        model.fileBrowserPreferences = ["1": "list"]

        await model.flushPendingWrites()

        let snap = backend.snapshot()
        #expect(snap[SettingsStore.keyThemeMode] as? String == "light")
        #expect(snap[SettingsStore.keyAccentColor] as? String == "purple")
        #expect(snap[SettingsStore.keyInterfaceStyle] as? String == "frostedGlass")
        #expect(snap[SettingsStore.keySidebarWidth] as? Double == 265)
        #expect(snap[SettingsModel.keySidebarCollapsed] as? Bool == true)
        #expect(snap["sidebar-servers-toggle"] as? Bool == false)
        #expect(snap["sidebar-files-toggle"] as? Bool == false)
        #expect(snap["server-sidebar-visible-src-1"] as? Bool == false)
        #expect(snap["file-source-sidebar-visible-file-1"] as? Bool == false)
        #expect(snap[SettingsModel.keyPinnedServerSourceId] as? String == "src-2")
        #expect(!model.isSourceVisibleInSidebar("src-1", isServer: true))
        #expect(model.isSourceVisibleInSidebar("src-2", isServer: true))
        #expect(!model.isSourceVisibleInSidebar("file-1", isServer: false))
    }

    @Test("sidebarWidth, volume, and danmaku fields clamp to valid bounds")
    func numericBoundsClamping() async {
        let (model, _, _) = await makeModel()

        model.sidebarWidth = 999
        #expect(model.sidebarWidth == 340)
        model.sidebarWidth = 50
        #expect(model.sidebarWidth == 170)

        model.volume = 180
        #expect(model.volume == 100)
        model.volume = -10
        #expect(model.volume == 0)

        model.danmakuFontSize = 100
        #expect(model.danmakuFontSize == 72)
        model.danmakuOpacity = -5
        #expect(model.danmakuOpacity == 0)
        model.danmakuArea = 5
        #expect(model.danmakuArea == 25)
        model.danmakuSpeed = 9.0
        #expect(model.danmakuSpeed == 2.0)

        await model.flushPendingWrites()
    }

    @Test("danmakuSettings snapshot exports normalized block rules and flags")
    func danmakuSettingsSnapshot() async {
        let (model, _, _) = await makeModel()

        model.danmakuEnabled = true
        model.danmakuFontSize = 30
        model.danmakuOpacity = 80
        model.danmakuArea = 50
        model.danmakuSpeed = 1.5
        model.danmakuShowScroll = true
        model.danmakuShowTop = false
        model.danmakuShowBottom = false
        model.danmakuShowFixed = true
        model.danmakuShowColored = false
        model.danmakuConversion = true
        model.danmakuBlockRules = "  spoiler \n\n  ^ad.*  "

        let snapshot: DanmakuSettings = model.danmakuSettings
        #expect(snapshot.enabled == true)
        #expect(snapshot.fontSize == 30)
        #expect(snapshot.opacity == 80)
        #expect(snapshot.area == 50)
        #expect(snapshot.speed == 1.5)
        #expect(snapshot.showScroll == true)
        #expect(snapshot.showTop == false)
        #expect(snapshot.showBottom == false)
        #expect(snapshot.showFixed == true)
        #expect(snapshot.showColored == false)
        #expect(snapshot.conversion == true)
        #expect(snapshot.blockRules == ["spoiler", "^ad.*"])

        await model.flushPendingWrites()
    }

    @Test("proxy mutations notify listener and compute effectiveProxy with per-source override")
    func proxySyncAndOverrides() async throws {
        let sysProxy = ProxySettings(enabled: true, host: "sys.proxy", port: 8888)
        let (model, _, _) = await makeModel(systemProxy: sysProxy)

        var lastNotified: ProxySettings?
        model.onProxyChanged = { lastNotified = $0 }

        #expect(model.effectiveProxy() == sysProxy)

        model.proxyMode = .custom
        model.proxyHost = "127.0.0.1"
        model.proxyPort = 7890
        model.proxyUsername = "alice"
        try await model.setProxyPassword("secret")
        await model.flushPendingWrites()

        #expect(lastNotified?.host == "127.0.0.1")
        #expect(lastNotified?.port == 7890)
        #expect(lastNotified?.requiresAuth == true)
        #expect(await model.proxyPassword() == "secret")
        #expect(model.effectiveProxy(sourceOverride: .off).enabled == false)
        #expect(model.effectiveProxy(sourceOverride: .system) == sysProxy)
    }

    @Test("OpenSubtitles credentials use original Keychain contract keys and stay out of UserDefaults")
    func openSubtitlesKeyStoredInSecureStore() async {
        let (model, backend, keychain) = await makeModel()

        model.openSubtitlesUsername = "reader"
        model.openSubtitlesPassword = "os-password-xyz"
        model.openSubtitlesApiKey = "os-secret-key-123"
        await model.flushPendingWrites()

        #expect(backend.snapshot()["settings:osApiKey"] == nil)
        #expect(backend.snapshot()["settings:osUsername"] == nil)
        #expect(backend.snapshot()["settings:osPassword"] == nil)
        #expect(await model.secrets.read("settings:osApiKey") == "os-secret-key-123")
        #expect(await model.secrets.read("settings:osUsername") == "reader")
        #expect(await model.secrets.read("settings:osPassword") == "os-password-xyz")
        #expect(!keychain.allEntries().isEmpty)

        // Reloading secrets hydrates all three values without writing back.
        await model.loadSecrets()
        #expect(model.openSubtitlesApiKey == "os-secret-key-123")
        #expect(model.openSubtitlesUsername == "reader")
        #expect(model.openSubtitlesPassword == "os-password-xyz")

        model.openSubtitlesApiKey = ""
        model.openSubtitlesUsername = ""
        model.openSubtitlesPassword = ""
        await model.flushPendingWrites()
        #expect(await model.secrets.read("settings:osApiKey") == nil)
        #expect(await model.secrets.read("settings:osUsername") == nil)
        #expect(await model.secrets.read("settings:osPassword") == nil)
    }

    @Test("tmdbApiKey mutation triggers onTmdbApiKeyChanged hot-reload callback")
    func tmdbApiKeyHotReloadCallback() async {
        let (model, backend, _) = await makeModel()
        var received: [String] = []
        model.onTmdbApiKeyChanged = { received.append($0) }

        model.tmdbApiKey = "tmdb-v3-key"
        model.tmdbApiKey = ""
        await model.flushPendingWrites()

        #expect(received == ["tmdb-v3-key", ""])
        #expect(backend.snapshot()[SettingsStore.keyTmdbApiKey] == nil)
    }

    @Test("playback cache policy callback fires when cacheMode or learningMode changes")
    func playbackCachePolicyCallbackFires() async {
        let (model, _, _) = await makeModel()

        var events: [(PlayerCacheMode, Bool)] = []
        model.onPlaybackCachePolicyChanged = { mode, learning in
            events.append((mode, learning))
        }

        model.cacheMode = .always
        model.learningMode = false
        await model.flushPendingWrites()

        #expect(events.count == 2)
        #expect(events[0].0 == .always)
        #expect(events[1].1 == false)
    }

    @Test("search history deduplicates and persists via SettingsStore")
    func searchHistoryRoundTrip() async {
        let (model, _, _) = await makeModel()

        await model.addSearchHistory("Dune")
        await model.addSearchHistory("Severance")
        await model.addSearchHistory("Dune")
        #expect(model.searchHistory == ["Dune", "Severance"])

        await model.removeSearchHistory("Severance")
        #expect(model.searchHistory == ["Dune"])

        await model.clearSearchHistory()
        #expect(model.searchHistory.isEmpty)
    }
}
