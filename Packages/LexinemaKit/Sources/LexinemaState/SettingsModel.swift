import Foundation
import LexinemaCore
import LexinemaDanmaku
import Observation

/// Fine-grained reactive wrapper around `SettingsStore` and `SecureStore`.
///
/// Every property mutation updates the observable state immediately on the main
/// actor and lazily persists only changed values to `SettingsStore` (secret
/// credentials go to `SecureStore`). Tests can call `await flushPendingWrites()`
/// to deterministically await all in-flight persistence tasks.
@Observable
@MainActor
public final class SettingsModel {
    // MARK: - Additional extension preference keys (UI shell & OpenSubtitles)

    public static let keySubtitleBottomPosition = "settings.learning.subtitleBottomPercent"
    public static let keyOpenSubtitlesApiKey = "settings:osApiKey"
    public static let keyOpenSubtitlesUsername = "settings:osUsername"
    public static let keyOpenSubtitlesPassword = "settings:osPassword"
    public static let keySidebarCollapsed = "settings.appearance.sidebarCollapsed"
    public static let keySidebarServersExpanded = "sidebar-servers-toggle"
    public static let keySidebarFilesExpanded = "sidebar-files-toggle"
    public static let keyServerSidebarVisiblePrefix = "server-sidebar-visible-"
    public static let keyFileSourceSidebarVisiblePrefix = "file-source-sidebar-visible-"
    public static let keyPinnedServerSourceId = "settings.appearance.pinnedServerSourceId"
    public static let keyFileBrowserPreferences = "settings.browser.filePreferences"

    public static func sidebarVisibilityKey(sourceId: String, isServer: Bool) -> String {
        "\(isServer ? keyServerSidebarVisiblePrefix : keyFileSourceSidebarVisiblePrefix)\(sourceId)"
    }

    // MARK: - Dependencies

    @ObservationIgnored public let store: SettingsStore
    @ObservationIgnored public let secrets: SecureStore
    @ObservationIgnored private let proxyService: ProxyService
    @ObservationIgnored private var isHydrating = false
    @ObservationIgnored private var writeTail: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var debouncedWrites: [String: (sleepTask: Task<Void, Never>, operation: @MainActor () async -> Void)] = [:]
    @ObservationIgnored private var cachedBlockRules: [String] = []

    private static let writeDebounceNanoseconds: UInt64 = 180_000_000

    /// Invoked whenever `language` changes (after `S.useLanguage(...)` is updated).
    @ObservationIgnored public var onLanguageChanged: (@MainActor (L10nLanguage) -> Void)?

    /// Invoked whenever any proxy setting changes, receiving the effective global proxy.
    @ObservationIgnored public var onProxyChanged: (@MainActor (ProxySettings) -> Void)?

    /// Invoked whenever `cacheMode` or `learningMode` changes.
    @ObservationIgnored public var onPlaybackCachePolicyChanged: (@MainActor (PlayerCacheMode, Bool) -> Void)?

    /// Invoked whenever `tmdbApiKey` changes so the scraper pipeline hot-reloads.
    @ObservationIgnored public var onTmdbApiKeyChanged: (@MainActor (String) -> Void)?

    // MARK: - Cached system proxy

    public private(set) var systemProxy: ProxySettings

    // MARK: - General & Appearance

    public var language: AppLanguage {
        didSet {
            guard !isHydrating, oldValue != language else { return }
            applyLanguageSideEffects(language)
            enqueueWrite { [store] in await store.setUiLanguage(self.language) }
        }
    }

    public var themeMode: AppThemeMode {
        didSet {
            guard !isHydrating, oldValue != themeMode else { return }
            enqueueWrite { [store] in await store.setUiThemeMode(self.themeMode) }
        }
    }

    public var accentColor: AccentColor {
        didSet {
            guard !isHydrating, oldValue != accentColor else { return }
            enqueueWrite { [store] in await store.setUiAccentColor(self.accentColor) }
        }
    }

    public var interfaceStyle: InterfaceStyle {
        didSet {
            guard !isHydrating, oldValue != interfaceStyle else { return }
            enqueueWrite { [store] in await store.setInterfaceStyle(self.interfaceStyle) }
        }
    }

    public var homeLayoutConfig: HomeLayoutConfig {
        didSet {
            guard !isHydrating, oldValue != homeLayoutConfig else { return }
            let next = homeLayoutConfig
            enqueueWrite { [store] in await store.setHomeLayout(next) }
        }
    }

    public var homeScope: String {
        didSet {
            guard !isHydrating, oldValue != homeScope else { return }
            let next = homeScope
            enqueueWrite { [store] in await store.setHomeScope(next) }
        }
    }

    public var sidebarWidth: Double {
        didSet {
            let clamped = min(max(sidebarWidth, 170.0), 340.0)
            if sidebarWidth != clamped {
                sidebarWidth = clamped
                return
            }
            guard !isHydrating, oldValue != sidebarWidth else { return }
            enqueueDebouncedWrite(key: SettingsStore.keySidebarWidth) { [store] in
                await store.setSidebarWidth(clamped)
            }
        }
    }

    public var sidebarCollapsed: Bool {
        didSet {
            guard !isHydrating, oldValue != sidebarCollapsed else { return }
            let next = sidebarCollapsed
            enqueueWrite { [store] in await store.setValue(Self.keySidebarCollapsed, next) }
        }
    }

    public var sidebarServersExpanded: Bool {
        didSet {
            guard !isHydrating, oldValue != sidebarServersExpanded else { return }
            let next = sidebarServersExpanded
            enqueueWrite { [store] in await store.setValue(Self.keySidebarServersExpanded, next) }
        }
    }

    public var sidebarFilesExpanded: Bool {
        didSet {
            guard !isHydrating, oldValue != sidebarFilesExpanded else { return }
            let next = sidebarFilesExpanded
            enqueueWrite { [store] in await store.setValue(Self.keySidebarFilesExpanded, next) }
        }
    }

    /// Reactive mirror of hidden sidebar source keys (`server-sidebar-visible-<id>` /
    /// `file-source-sidebar-visible-<id>`). Mutate via `setSourceVisibleInSidebar(_:isServer:visible:)`.
    public private(set) var hiddenServerSourceIds: Set<String> = []
    public private(set) var hiddenFileSourceIds: Set<String> = []

    public var pinnedServerSourceId: String? {
        didSet {
            guard !isHydrating, oldValue != pinnedServerSourceId else { return }
            let next = pinnedServerSourceId
            enqueueWrite { [store] in
                if let next, !next.isEmpty {
                    await store.setValue(Self.keyPinnedServerSourceId, next)
                } else {
                    await store.removeValue(Self.keyPinnedServerSourceId)
                }
            }
        }
    }

    public var fileBrowserPreferences: [String: String] {
        didSet {
            guard !isHydrating, oldValue != fileBrowserPreferences else { return }
            let encoded = Self.encodeStringDict(fileBrowserPreferences)
            enqueueWrite { [store] in await store.setValue(Self.keyFileBrowserPreferences, encoded) }
        }
    }

    public var imageCacheMaxBytes: Int {
        didSet {
            guard !isHydrating, oldValue != imageCacheMaxBytes else { return }
            let next = imageCacheMaxBytes
            enqueueWrite { [store] in await store.setImageCacheMaxBytes(next) }
        }
    }

    public var telemetryEnabled: Bool {
        didSet {
            guard !isHydrating, oldValue != telemetryEnabled else { return }
            let next = telemetryEnabled
            enqueueWrite { [store] in await store.setTelemetryEnabled(next) }
        }
    }

    // MARK: - Playback

    public var playbackMode: PlaybackMode {
        didSet {
            guard !isHydrating, oldValue != playbackMode else { return }
            let next = playbackMode
            enqueueWrite { [store] in await store.setPlaybackModeValue(next) }
        }
    }

    public var cacheMode: PlayerCacheMode {
        didSet {
            guard !isHydrating, oldValue != cacheMode else { return }
            let next = cacheMode
            let learning = learningMode
            enqueueWrite { [store] in await store.setCacheModeValue(next) }
            onPlaybackCachePolicyChanged?(next, learning)
        }
    }

    public var volume: Double {
        didSet {
            let clamped = min(max(volume, 0.0), 100.0)
            if volume != clamped {
                volume = clamped
                return
            }
            guard !isHydrating, oldValue != volume else { return }
            enqueueDebouncedWrite(key: SettingsStore.keyVolume) { [store] in
                await store.setVolume(clamped)
            }
        }
    }

    public var seekPreviewEnabled: Bool {
        didSet {
            guard !isHydrating, oldValue != seekPreviewEnabled else { return }
            let next = seekPreviewEnabled
            enqueueWrite { [store] in await store.setProgressPreview(next) }
        }
    }

    public var autoHideControls: Bool {
        didSet {
            guard !isHydrating, oldValue != autoHideControls else { return }
            let next = autoHideControls
            enqueueWrite { [store] in await store.setAutoHideControls(next) }
        }
    }

    public var autoFitWindow: Bool {
        didSet {
            guard !isHydrating, oldValue != autoFitWindow else { return }
            let next = autoFitWindow
            enqueueWrite { [store] in await store.setAdaptAspectRatio(next) }
        }
    }

    public var autoFullscreenOnPlay: Bool {
        didSet {
            guard !isHydrating, oldValue != autoFullscreenOnPlay else { return }
            let next = autoFullscreenOnPlay
            enqueueWrite { [store] in await store.setAutoFullscreen(next) }
        }
    }

    public var autoSelectTrack: Bool {
        didSet {
            guard !isHydrating, oldValue != autoSelectTrack else { return }
            let next = autoSelectTrack
            enqueueWrite { [store] in await store.setShowAutoTracks(next) }
        }
    }

    public var showNetworkSpeed: Bool {
        didSet {
            guard !isHydrating, oldValue != showNetworkSpeed else { return }
            let next = showNetworkSpeed
            enqueueWrite { [store] in await store.setShowNetworkSpeed(next) }
        }
    }

    public var introSkipMode: SegmentSkipMode {
        didSet {
            guard !isHydrating, oldValue != introSkipMode else { return }
            let next = introSkipMode
            enqueueWrite { [store] in await store.setIntroSkipMode(next) }
        }
    }

    public var outroSkipMode: SegmentSkipMode {
        didSet {
            guard !isHydrating, oldValue != outroSkipMode else { return }
            let next = outroSkipMode
            enqueueWrite { [store] in await store.setCreditsSkipMode(next) }
        }
    }

    public var rememberSpeed: Bool {
        didSet {
            guard !isHydrating, oldValue != rememberSpeed else { return }
            let next = rememberSpeed
            enqueueWrite { [store] in await store.setRememberSpeed(next) }
        }
    }

    public var playbackSpeed: Double {
        didSet {
            let clamped = min(max(playbackSpeed, 0.5), 4.0)
            if playbackSpeed != clamped {
                playbackSpeed = clamped
                return
            }
            guard !isHydrating, oldValue != playbackSpeed else { return }
            enqueueDebouncedWrite(key: SettingsStore.keyPlaybackSpeed) { [store] in
                await store.setPlaybackSpeed(clamped)
            }
        }
    }

    public var dragToMoveWindow: Bool {
        didSet {
            guard !isHydrating, oldValue != dragToMoveWindow else { return }
            let next = dragToMoveWindow
            enqueueWrite { [store] in await store.setDragToMoveWindow(next) }
        }
    }

    public var playerAlwaysOnTop: Bool {
        didSet {
            guard !isHydrating, oldValue != playerAlwaysOnTop else { return }
            let next = playerAlwaysOnTop
            enqueueWrite { [store] in await store.setPlayerAlwaysOnTop(next) }
        }
    }

    public var playerSubtitleScale: Double {
        didSet {
            let clamped = min(max(playerSubtitleScale, PlayerSubtitleStyle.minScale), PlayerSubtitleStyle.maxScale)
            if playerSubtitleScale != clamped {
                playerSubtitleScale = clamped
                return
            }
            guard !isHydrating, oldValue != playerSubtitleScale else { return }
            enqueueDebouncedWrite(key: SettingsStore.keyPlayerSubtitleScale) { [store] in
                await store.setPlayerSubtitleScale(clamped)
            }
        }
    }

    // MARK: - Subtitles

    public var preferredSubtitleLanguages: String {
        didSet {
            guard !isHydrating, oldValue != preferredSubtitleLanguages else { return }
            let next = preferredSubtitleLanguages
            enqueueWrite { [store] in await store.setPreferredSubtitleLanguage(next) }
        }
    }

    public var subtitleSearchLanguages: String {
        didSet {
            guard !isHydrating, oldValue != subtitleSearchLanguages else { return }
            let next = subtitleSearchLanguages
            enqueueWrite { [store] in await store.setSearchSubtitleLanguage(next) }
        }
    }

    public var openSubtitlesApiKey: String {
        didSet {
            guard !isHydrating, oldValue != openSubtitlesApiKey else { return }
            let next = openSubtitlesApiKey
            enqueueWrite { [secrets] in
                if next.isEmpty {
                    await secrets.delete(Self.keyOpenSubtitlesApiKey)
                } else {
                    try? await secrets.write(Self.keyOpenSubtitlesApiKey, next)
                }
            }
        }
    }

    public var openSubtitlesUsername: String {
        didSet {
            guard !isHydrating, oldValue != openSubtitlesUsername else { return }
            let next = openSubtitlesUsername
            enqueueWrite { [secrets] in
                if next.isEmpty {
                    await secrets.delete(Self.keyOpenSubtitlesUsername)
                } else {
                    try? await secrets.write(Self.keyOpenSubtitlesUsername, next)
                }
            }
        }
    }

    public var openSubtitlesPassword: String {
        didSet {
            guard !isHydrating, oldValue != openSubtitlesPassword else { return }
            let next = openSubtitlesPassword
            enqueueWrite { [secrets] in
                if next.isEmpty {
                    await secrets.delete(Self.keyOpenSubtitlesPassword)
                } else {
                    try? await secrets.write(Self.keyOpenSubtitlesPassword, next)
                }
            }
        }
    }

    // MARK: - Danmaku

    public var danmakuEnabled: Bool {
        didSet {
            guard !isHydrating, oldValue != danmakuEnabled else { return }
            let next = danmakuEnabled
            enqueueWrite { [store] in await store.setDanmakuEnabled(next) }
        }
    }

    public var danmakuApis: String {
        didSet {
            guard !isHydrating, oldValue != danmakuApis else { return }
            let next = danmakuApis
            enqueueWrite { [store] in await store.setDanmakuApis(next) }
        }
    }

    public var danmakuFontSize: Int {
        didSet {
            let clamped = min(max(danmakuFontSize, 12), 72)
            if danmakuFontSize != clamped {
                danmakuFontSize = clamped
                return
            }
            guard !isHydrating, oldValue != danmakuFontSize else { return }
            enqueueDebouncedWrite(key: SettingsStore.keyDanmakuFontSize) { [store] in
                await store.setDanmakuFontSize(clamped)
            }
        }
    }

    public var danmakuOpacity: Int {
        didSet {
            let clamped = min(max(danmakuOpacity, 0), 100)
            if danmakuOpacity != clamped {
                danmakuOpacity = clamped
                return
            }
            guard !isHydrating, oldValue != danmakuOpacity else { return }
            enqueueDebouncedWrite(key: SettingsStore.keyDanmakuOpacity) { [store] in
                await store.setDanmakuOpacity(clamped)
            }
        }
    }

    public var danmakuArea: Int {
        didSet {
            let clamped = min(max(danmakuArea, 25), 100)
            if danmakuArea != clamped {
                danmakuArea = clamped
                return
            }
            guard !isHydrating, oldValue != danmakuArea else { return }
            enqueueDebouncedWrite(key: SettingsStore.keyDanmakuArea) { [store] in
                await store.setDanmakuArea(clamped)
            }
        }
    }

    public var danmakuSpeed: Double {
        didSet {
            let clamped = min(max(danmakuSpeed, 0.5), 2.0)
            if danmakuSpeed != clamped {
                danmakuSpeed = clamped
                return
            }
            guard !isHydrating, oldValue != danmakuSpeed else { return }
            enqueueDebouncedWrite(key: SettingsStore.keyDanmakuSpeed) { [store] in
                await store.setDanmakuSpeed(clamped)
            }
        }
    }

    public var danmakuShowScroll: Bool {
        didSet {
            guard !isHydrating, oldValue != danmakuShowScroll else { return }
            let next = danmakuShowScroll
            enqueueWrite { [store] in await store.setDanmakuShowScroll(next) }
        }
    }

    public var danmakuShowTop: Bool {
        didSet {
            guard !isHydrating, oldValue != danmakuShowTop else { return }
            let next = danmakuShowTop
            enqueueWrite { [store] in await store.setDanmakuShowTop(next) }
        }
    }

    public var danmakuShowBottom: Bool {
        didSet {
            guard !isHydrating, oldValue != danmakuShowBottom else { return }
            let next = danmakuShowBottom
            enqueueWrite { [store] in await store.setDanmakuShowBottom(next) }
        }
    }

    public var danmakuShowFixed: Bool {
        didSet {
            guard !isHydrating, oldValue != danmakuShowFixed else { return }
            let next = danmakuShowFixed
            enqueueWrite { [store] in await store.setDanmakuShowFixed(next) }
        }
    }

    public var danmakuShowColored: Bool {
        didSet {
            guard !isHydrating, oldValue != danmakuShowColored else { return }
            let next = danmakuShowColored
            enqueueWrite { [store] in await store.setDanmakuShowColored(next) }
        }
    }

    public var danmakuConversion: Bool {
        didSet {
            guard !isHydrating, oldValue != danmakuConversion else { return }
            let next = danmakuConversion
            enqueueWrite { [store] in await store.setDanmakuConversion(next) }
        }
    }

    public var danmakuBlockRules: String {
        didSet {
            if oldValue != danmakuBlockRules {
                cachedBlockRules = Self.parseBlockRules(danmakuBlockRules)
            }
            guard !isHydrating, oldValue != danmakuBlockRules else { return }
            let next = danmakuBlockRules
            enqueueDebouncedWrite(key: SettingsStore.keyDanmakuBlockRules) { [store] in
                await store.setDanmakuBlockRules(next)
            }
        }
    }

    /// Snapshot passed into `DanmakuFilter` / `DanmakuSession`.
    public var danmakuSettings: DanmakuSettings {
        DanmakuSettings(
            enabled: danmakuEnabled,
            fontSize: danmakuFontSize,
            opacity: danmakuOpacity,
            area: danmakuArea,
            speed: danmakuSpeed,
            showScroll: danmakuShowScroll,
            showTop: danmakuShowTop,
            showBottom: danmakuShowBottom,
            showFixed: danmakuShowFixed,
            showColored: danmakuShowColored,
            conversion: danmakuConversion,
            blockRules: cachedBlockRules
        )
    }

    // MARK: - Learning

    public var learningMode: Bool {
        didSet {
            guard !isHydrating, oldValue != learningMode else { return }
            let next = learningMode
            let mode = cacheMode
            enqueueWrite { [store] in await store.setLearningEnabled(next) }
            onPlaybackCachePolicyChanged?(mode, next)
        }
    }

    public var wordHoverLookup: Bool {
        didSet {
            guard !isHydrating, oldValue != wordHoverLookup else { return }
            let next = wordHoverLookup
            enqueueWrite { [store] in await store.setHoverLookup(next) }
        }
    }

    public var sentenceNavigation: Bool {
        didSet {
            guard !isHydrating, oldValue != sentenceNavigation else { return }
            let next = sentenceNavigation
            enqueueWrite { [store] in await store.setSentenceNavigation(next) }
        }
    }

    public var showSubtitleTranslation: Bool {
        didSet {
            guard !isHydrating, oldValue != showSubtitleTranslation else { return }
            let next = showSubtitleTranslation
            enqueueWrite { [store] in await store.setShowTranslation(next) }
        }
    }

    public var subtitleBottomPosition: Bool {
        didSet {
            guard !isHydrating, oldValue != subtitleBottomPosition else { return }
            let next = subtitleBottomPosition
            enqueueWrite { [store] in await store.setSubtitleBottom(next) }
        }
    }

    public var showSubtitleList: Bool {
        didSet {
            guard !isHydrating, oldValue != showSubtitleList else { return }
            let next = showSubtitleList
            enqueueWrite { [store] in await store.setSubtitleList(next) }
        }
    }

    public var subtitleStyle: SubtitleStyle {
        didSet {
            guard !isHydrating, oldValue != subtitleStyle else { return }
            let next = subtitleStyle
            enqueueWrite { [store] in await store.setSubtitleStyleValue(next) }
        }
    }

    public var playerSubtitleStyle: PlayerSubtitleStyle {
        didSet {
            guard !isHydrating, oldValue != playerSubtitleStyle else { return }
            let next = playerSubtitleStyle
            enqueueWrite { [store] in await store.setPlayerSubtitleStyleValue(next) }
        }
    }

    public var translationTargetLanguage: String {
        didSet {
            guard !isHydrating, oldValue != translationTargetLanguage else { return }
            let next = translationTargetLanguage
            enqueueWrite { [store] in await store.setTranslationLanguage(next) }
        }
    }

    // MARK: - Proxy

    public var proxyMode: ProxyMode {
        didSet {
            guard !isHydrating, oldValue != proxyMode else { return }
            let next = proxyMode
            enqueueWrite { [store] in await store.setProxyMode(next) }
            onProxyChanged?(effectiveProxy())
        }
    }

    public var proxyHost: String {
        didSet {
            guard !isHydrating, oldValue != proxyHost else { return }
            let next = proxyHost
            enqueueWrite { [store] in await store.setProxyHost(next) }
            onProxyChanged?(effectiveProxy())
        }
    }

    public var proxyPort: Int {
        didSet {
            guard !isHydrating, oldValue != proxyPort else { return }
            let next = proxyPort
            enqueueWrite { [store] in await store.setProxyPort(next) }
            onProxyChanged?(effectiveProxy())
        }
    }

    public var proxyUsername: String {
        didSet {
            guard !isHydrating, oldValue != proxyUsername else { return }
            let next = proxyUsername
            enqueueWrite { [store] in await store.setProxyUsername(next) }
            onProxyChanged?(effectiveProxy())
        }
    }

    // MARK: - Scraper & Search

    public var tmdbApiKey: String {
        didSet {
            guard !isHydrating, oldValue != tmdbApiKey else { return }
            let next = tmdbApiKey
            enqueueWrite { [store] in
                await store.setTmdbApiKey(next.isEmpty ? nil : next)
            }
            onTmdbApiKeyChanged?(next)
        }
    }

    public var searchHistory: [String] = []

    // MARK: - Init & Hydration

    public init(
        store: SettingsStore,
        secrets: SecureStore? = nil,
        proxyService: ProxyService = ProxyService()
    ) {
        self.store = store
        self.secrets = secrets ?? SecureStore()
        self.proxyService = proxyService
        self.systemProxy = proxyService.readSystemProxy()

        self.language = .system
        self.themeMode = .system
        self.accentColor = .blue
        self.interfaceStyle = .liquidGlass
        self.homeLayoutConfig = .defaults
        self.homeScope = "all"
        self.sidebarWidth = SettingsStore.defaultSidebarWidth
        self.sidebarCollapsed = false
        self.sidebarServersExpanded = true
        self.sidebarFilesExpanded = true
        self.hiddenServerSourceIds = []
        self.hiddenFileSourceIds = []
        self.pinnedServerSourceId = nil
        self.fileBrowserPreferences = [:]
        self.imageCacheMaxBytes = SettingsStore.defaultImageCacheMaxBytes
        self.telemetryEnabled = SettingsStore.defaultTelemetryEnabled

        self.playbackMode = .sequential
        self.cacheMode = .followLearning
        self.volume = SettingsStore.defaultVolume
        self.seekPreviewEnabled = SettingsStore.defaultProgressPreview
        self.autoHideControls = SettingsStore.defaultAutoHideControls
        self.autoFitWindow = SettingsStore.defaultAdaptAspectRatio
        self.autoFullscreenOnPlay = false
        self.autoSelectTrack = SettingsStore.defaultShowAutoTracks
        self.showNetworkSpeed = SettingsStore.defaultShowNetworkSpeed
        self.introSkipMode = .never
        self.outroSkipMode = .never
        self.rememberSpeed = true
        self.playbackSpeed = 1.0
        self.dragToMoveWindow = true
        self.playerAlwaysOnTop = false
        self.playerSubtitleScale = SettingsStore.defaultPlayerSubtitleScale

        self.preferredSubtitleLanguages = SettingsStore.defaultSubtitleLanguage
        self.subtitleSearchLanguages = SettingsStore.defaultSubtitleLanguage
        self.openSubtitlesApiKey = ""
        self.openSubtitlesUsername = ""
        self.openSubtitlesPassword = ""

        self.danmakuEnabled = SettingsStore.defaultDanmakuEnabled
        self.danmakuApis = ""
        self.danmakuFontSize = SettingsStore.defaultDanmakuFontSize
        self.danmakuOpacity = SettingsStore.defaultDanmakuOpacity
        self.danmakuArea = SettingsStore.defaultDanmakuArea
        self.danmakuSpeed = SettingsStore.defaultDanmakuSpeed
        self.danmakuShowScroll = true
        self.danmakuShowTop = true
        self.danmakuShowBottom = true
        self.danmakuShowFixed = true
        self.danmakuShowColored = true
        self.danmakuConversion = false
        self.danmakuBlockRules = ""

        self.learningMode = SettingsStore.defaultLearningEnabled
        self.wordHoverLookup = SettingsStore.defaultHoverLookup
        self.sentenceNavigation = SettingsStore.defaultSentenceNavigation
        self.showSubtitleTranslation = true
        self.subtitleBottomPosition = SettingsStore.defaultSubtitleBottom
        self.showSubtitleList = SettingsStore.defaultSubtitleList
        self.subtitleStyle = .fallback
        self.playerSubtitleStyle = .fallback
        self.translationTargetLanguage = SettingsStore.defaultTranslationLanguage

        self.proxyMode = .system
        self.proxyHost = ""
        self.proxyPort = 0
        self.proxyUsername = ""
        self.tmdbApiKey = ""

        hydrateFromStore()
    }

    /// Reload all observable properties from `store` without triggering redundant writes.
    public func hydrateFromStore() {
        isHydrating = true
        defer { isHydrating = false }

        language = store.uiLanguage
        themeMode = store.uiThemeMode
        accentColor = store.uiAccentColor
        interfaceStyle = store.interfaceStyle
        homeLayoutConfig = store.homeLayout
        homeScope = store.homeScope
        sidebarWidth = store.sidebarWidth
        sidebarCollapsed = Self.boolRaw(store.raw(Self.keySidebarCollapsed), fallback: false)
        sidebarServersExpanded = Self.boolRaw(store.raw(Self.keySidebarServersExpanded), fallback: true)
        sidebarFilesExpanded = Self.boolRaw(store.raw(Self.keySidebarFilesExpanded), fallback: true)
        var hiddenServers = Set<String>()
        var hiddenFiles = Set<String>()
        for (key, value) in store.rawValues {
            if key.hasPrefix(Self.keyServerSidebarVisiblePrefix) {
                let id = String(key.dropFirst(Self.keyServerSidebarVisiblePrefix.count))
                if !id.isEmpty && !Self.boolRaw(value, fallback: true) {
                    hiddenServers.insert(id)
                }
            } else if key.hasPrefix(Self.keyFileSourceSidebarVisiblePrefix) {
                let id = String(key.dropFirst(Self.keyFileSourceSidebarVisiblePrefix.count))
                if !id.isEmpty && !Self.boolRaw(value, fallback: true) {
                    hiddenFiles.insert(id)
                }
            }
        }
        hiddenServerSourceIds = hiddenServers
        hiddenFileSourceIds = hiddenFiles
        pinnedServerSourceId = (store.raw(Self.keyPinnedServerSourceId) as? String).flatMap { $0.isEmpty ? nil : $0 }
        fileBrowserPreferences = Self.decodeStringDict(store.raw(Self.keyFileBrowserPreferences) as? String)
        imageCacheMaxBytes = store.imageCacheMaxBytes
        telemetryEnabled = store.telemetryEnabled

        playbackMode = store.playbackModeValue
        cacheMode = store.cacheModeValue
        volume = store.volume
        seekPreviewEnabled = store.progressPreview
        autoHideControls = store.autoHideControls
        autoFitWindow = store.adaptAspectRatio
        autoFullscreenOnPlay = store.autoFullscreen
        autoSelectTrack = store.showAutoTracks
        showNetworkSpeed = store.showNetworkSpeed
        introSkipMode = store.introSkipMode
        outroSkipMode = store.creditsSkipMode
        rememberSpeed = store.rememberSpeed
        playbackSpeed = store.playbackSpeed
        dragToMoveWindow = store.dragToMoveWindow
        playerAlwaysOnTop = store.playerAlwaysOnTop
        playerSubtitleScale = store.playerSubtitleScale

        preferredSubtitleLanguages = store.preferredSubtitleLanguage
        subtitleSearchLanguages = store.searchSubtitleLanguage

        danmakuEnabled = store.danmakuEnabled
        danmakuApis = store.danmakuApis
        danmakuFontSize = store.danmakuFontSize
        danmakuOpacity = store.danmakuOpacity
        danmakuArea = store.danmakuArea
        danmakuSpeed = store.danmakuSpeed
        danmakuShowScroll = store.danmakuShowScroll
        danmakuShowTop = store.danmakuShowTop
        danmakuShowBottom = store.danmakuShowBottom
        danmakuShowFixed = store.danmakuShowFixed
        danmakuShowColored = store.danmakuShowColored
        danmakuConversion = store.danmakuConversion
        danmakuBlockRules = store.danmakuBlockRules

        learningMode = store.learningEnabled
        wordHoverLookup = store.hoverLookup
        sentenceNavigation = store.sentenceNavigation
        showSubtitleTranslation = store.showTranslation
        subtitleBottomPosition = store.subtitleBottom
        showSubtitleList = store.subtitleList
        subtitleStyle = store.subtitleStyleValue
        playerSubtitleStyle = store.playerSubtitleStyleValue
        translationTargetLanguage = store.translationLanguage

        proxyMode = store.proxyMode
        proxyHost = store.proxyHost
        proxyPort = store.proxyPort
        proxyUsername = store.proxyUsername
        tmdbApiKey = store.tmdbApiKey ?? ""
        searchHistory = store.searchHistory

        S.useLanguage(Self.resolveLanguage(language))
    }

    /// Load secret credentials (OpenSubtitles API key / username / password) from `SecureStore`.
    public func loadSecrets() async {
        let key = await secrets.read(Self.keyOpenSubtitlesApiKey) ?? ""
        let user = await secrets.read(Self.keyOpenSubtitlesUsername) ?? ""
        let pass = await secrets.read(Self.keyOpenSubtitlesPassword) ?? ""
        isHydrating = true
        openSubtitlesApiKey = key
        openSubtitlesUsername = user
        openSubtitlesPassword = pass
        isHydrating = false
    }

    /// Refresh the cached macOS system proxy from `ProxyService`.
    @discardableResult
    public func refreshSystemProxy() -> ProxySettings {
        let updated = proxyService.readSystemProxy()
        systemProxy = updated
        onProxyChanged?(effectiveProxy())
        return updated
    }

    /// Compute the effective proxy settings given an optional per-source override.
    public func effectiveProxy(sourceOverride: SourceProxyMode? = nil) -> ProxySettings {
        ProxyService.effectiveProxy(
            mode: proxyMode,
            sourceOverride: sourceOverride,
            systemProxy: systemProxy,
            host: proxyHost,
            port: proxyPort,
            username: proxyUsername
        )
    }

    /// Read the proxy password stored in Keychain / `SecureStore`.
    public func proxyPassword() async -> String {
        await store.proxyPassword()
    }

    /// Write the proxy password to Keychain / `SecureStore` and notify listeners.
    public func setProxyPassword(_ password: String) async throws {
        try await store.setProxyPassword(password)
        onProxyChanged?(effectiveProxy())
    }

    /// Check whether a server or file source is visible in the sidebar.
    /// Reads the original `server-sidebar-visible-<id>` / `file-source-sidebar-visible-<id>` contract.
    public func isSourceVisibleInSidebar(_ sourceId: String, isServer: Bool) -> Bool {
        if isServer {
            return !hiddenServerSourceIds.contains(sourceId)
        }
        return !hiddenFileSourceIds.contains(sourceId)
    }

    /// Persist per-source sidebar visibility using the original contract keys:
    /// `server-sidebar-visible-<id>` or `file-source-sidebar-visible-<id>`.
    public func setSourceVisibleInSidebar(_ sourceId: String, isServer: Bool, visible: Bool) {
        if isServer {
            if visible {
                hiddenServerSourceIds.remove(sourceId)
            } else {
                hiddenServerSourceIds.insert(sourceId)
            }
        } else {
            if visible {
                hiddenFileSourceIds.remove(sourceId)
            } else {
                hiddenFileSourceIds.insert(sourceId)
            }
        }
        let key = Self.sidebarVisibilityKey(sourceId: sourceId, isServer: isServer)
        enqueueWrite { [store] in await store.setValue(key, visible) }
    }

    /// Add a search term to history and persist.
    public func addSearchHistory(_ query: String) async {
        await store.addSearchHistory(query)
        searchHistory = store.searchHistory
    }

    public func removeSearchHistory(_ query: String) async {
        await store.removeSearchHistory(query)
        searchHistory = store.searchHistory
    }

    public func clearSearchHistory() async {
        await store.clearSearchHistory()
        searchHistory = []
    }

    /// Await all queued and debounced lazy-write tasks (used by tests and `prepareQuit()`).
    public func flushPendingWrites() async {
        if !debouncedWrites.isEmpty {
            let pending = debouncedWrites
            debouncedWrites.removeAll()
            for (_, entry) in pending {
                entry.sleepTask.cancel()
                enqueueWrite(entry.operation)
            }
        }
        while let tail = writeTail?.task {
            await tail.value
        }
    }

    /// Flush writes and call `SettingsStore.sync()`.
    public func sync() async {
        await flushPendingWrites()
        await store.sync()
    }

    // MARK: - Helpers

    public static func resolveLanguage(_ appLanguage: AppLanguage) -> L10nLanguage {
        switch appLanguage {
        case .english:
            return .english
        case .simplifiedChinese:
            return .simplifiedChinese
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "zh"
            return preferred.hasPrefix("en") ? .english : .simplifiedChinese
        }
    }

    private func applyLanguageSideEffects(_ appLanguage: AppLanguage) {
        let resolved = Self.resolveLanguage(appLanguage)
        S.useLanguage(resolved)
        onLanguageChanged?(resolved)
    }

    private func enqueueDebouncedWrite(key: String, _ operation: @escaping @MainActor () async -> Void) {
        debouncedWrites[key]?.sleepTask.cancel()
        let sleepTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.writeDebounceNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            if let entry = self.debouncedWrites.removeValue(forKey: key) {
                self.enqueueWrite(entry.operation)
            }
        }
        debouncedWrites[key] = (sleepTask: sleepTask, operation: operation)
    }

    private func enqueueWrite(_ operation: @escaping @MainActor () async -> Void) {
        let prev = writeTail?.task
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            await prev?.value
            await operation()
            if self?.writeTail?.id == id {
                self?.writeTail = nil
            }
        }
        writeTail = (id, task)
    }

    private static func parseBlockRules(_ raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        return raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func boolRaw(_ raw: Any?, fallback: Bool) -> Bool {
        guard let raw else { return fallback }
        if let value = raw as? Bool { return value }
        if let num = raw as? NSNumber { return num.boolValue }
        if let str = raw as? String {
            if str == "1" || str.lowercased() == "true" { return true }
            if str == "0" || str.lowercased() == "false" { return false }
        }
        return fallback
    }

    private static func encodeStringDict(_ dict: [String: String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    private static func decodeStringDict(_ raw: String?) -> [String: String] {
        guard let raw, !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return [:]
        }
        return dict
    }
}
