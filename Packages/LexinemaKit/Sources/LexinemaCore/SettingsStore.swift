import Foundation

/// Preferences backend abstraction. On macOS the original uses `NSUserDefaults`
/// with the bare keys (`contract/pref_keys.txt`) — no `flutter.` prefix.
public protocol PrefsBackend: Sendable {
    /// All key/value pairs in this app's domain.
    func loadAll() async -> [String: Any]
    func write(_ key: String, _ value: Any?) async
    func remove(_ key: String) async
    func sync() async
    func keys() async -> [String]
}

/// Test / headless backend: a plain dictionary plus write counters.
public final class MemoryPrefsBackend: PrefsBackend, @unchecked Sendable {
    private let lock = NSLock()
    public private(set) var values: [String: Any]
    public private(set) var syncCount = 0
    /// Every `write` call that reached the backend (including no-op writes).
    public private(set) var writes: [(key: String, value: Any?)] = []
    public private(set) var removals: [String] = []

    public init(_ initial: [String: Any] = [:]) {
        self.values = initial
    }

    public func loadAll() async -> [String: Any] {
        withLock { values }
    }

    public func write(_ key: String, _ value: Any?) async {
        withLock {
            if let value {
                values[key] = value
            } else {
                values.removeValue(forKey: key)
            }
            writes.append((key, value))
        }
    }

    public func remove(_ key: String) async {
        withLock {
            values.removeValue(forKey: key)
            removals.append(key)
        }
    }

    public func sync() async {
        withLock { syncCount += 1 }
    }

    public func keys() async -> [String] {
        withLock { Array(values.keys) }
    }

    /// Snapshot of the stored values.
    public func snapshot() -> [String: Any] { withLock { values } }

    public func resetWriteLog() {
        withLock {
            writes = []
            removals = []
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Production backend: writes directly to `UserDefaults.standard` with bare
/// (no prefix) keys.
public final class UserDefaultsPrefsBackend: PrefsBackend, @unchecked Sendable {
    private let defaults: UserDefaults
    private let domain: String?
    private let lock = NSLock()

    /// - Parameter domain: when set, the backend operates on that dedicated
    ///   suite (used by tests / the app's own domain); nil = the app's own
    ///   preference domain (`Bundle.main.bundleIdentifier`, equivalent to
    ///   `defaults read <bundle id>` — never `UserDefaults.standard`'s merged
    ///   view, which includes hundreds of `NSGlobalDomain` / `NSArgumentDomain`
    ///   system keys).
    public init(domain: String? = nil) {
        if let domain {
            self.defaults = UserDefaults(suiteName: domain) ?? .standard
        } else {
            self.defaults = .standard
        }
        self.domain = domain
    }

    /// The preference domain this backend reads from: the explicit suite, or
    /// the app's bundle identifier (the original Runner's `ownDomain()`).
    public var targetDomain: String? {
        domain ?? Bundle.main.bundleIdentifier
    }

    public func loadAll() async -> [String: Any] {
        withLock {
            guard let targetDomain = domain ?? Bundle.main.bundleIdentifier else { return [:] }
            if let persistent = defaults.persistentDomain(forName: targetDomain) {
                return persistent
            }
            return [String: Any]()
        }
    }

    public func write(_ key: String, _ value: Any?) async {
        withLock {
            if let value {
                defaults.set(value, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }

    public func remove(_ key: String) async {
        withLockVoid { defaults.removeObject(forKey: key) }
    }

    public func sync() async {
        // UserDefaults persists asynchronously via cfprefsd; deprecated synchronize() removed.
    }

    private func withLockVoid(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        body()
    }

    public func keys() async -> [String] {
        withLock {
            guard let targetDomain = domain ?? Bundle.main.bundleIdentifier,
                  let persistent = defaults.persistentDomain(forName: targetDomain) else {
                return []
            }
            return Array(persistent.keys)
        }
    }

    /// Migrate the legacy domain `app.vidzer.vidzerClone` into this domain.
    ///
    /// Mirrors `migrateLegacyPrefsIfNeeded` in `macos/Runner/MainFlutterWindow.swift`:
    /// each key is copied only when the current domain has no value, and the
    /// `lexinema.migrated.v1` marker gates the whole pass (idempotent).
    @discardableResult
    public func migrateLegacyPrefsIfNeeded(
        legacyDomain: String = UserDefaultsPrefsBackend.legacyDomain,
        marker: String = UserDefaultsPrefsBackend.migrationMarker
    ) -> Bool {
        withLock {
            if defaults.bool(forKey: marker) { return false }
            var migratedAny = false
            if let legacy = defaults.persistentDomain(forName: legacyDomain), !legacy.isEmpty {
                for (key, value) in legacy where defaults.object(forKey: key) == nil {
                    defaults.set(value, forKey: key)
                    migratedAny = true
                }
            }
            defaults.set(true, forKey: marker)
            return migratedAny
        }
    }

    /// The pre-rename preference domain.
    public static let legacyDomain = "app.vidzer.vidzerClone"
    /// The migration guard key.
    public static let migrationMarker = "lexinema.migrated.v1"

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

// MARK: - SettingsStore

/// Settings access — port of `lib/services/settings_store.dart`.
///
/// Consistency rules:
/// * **Key names are verbatim** (the `settings.*`, `updates.*`, `telemetry.*`,
///   `device.identity`, `license.installation.v1` contract keys).
/// * **Writes are lazy**: only a changed value hits the backend (the original
///   writes per-key through shared_preferences; first launch only writes ~10
///   keys, not the whole set).
/// * Static-extracted key names carry a stray trailing character (e.g.
///   `settings.player.autoHideControlsr`); those contract rows are matched by
///   stripping the trailing char.
public final class SettingsStore: @unchecked Sendable {
    public let backend: PrefsBackend
    private let secrets: SecureStore
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    private var loaded = false
    private var cachedSubtitleStyle: (raw: String, value: SubtitleStyle)?
    private var cachedPlayerSubtitleStyle: (raw: String, value: PlayerSubtitleStyle)?
    private var cachedHomeLayout: (raw: String?, value: HomeLayoutConfig)?
    private var cachedSearchHistory: (raw: String, value: [String])?

    // MARK: Defaults

    public static let defaultVolume: Double = 100 // 0–100 (measured `100`, not 0–1)
    public static let defaultSkipIntro = false
    public static let defaultShowAutoTracks = true
    public static let defaultProgressPreview = true
    public static let defaultAutoHideControls = true
    public static let defaultAdaptAspectRatio = true
    public static let defaultLearningEnabled = true
    public static let defaultHoverLookup = true
    public static let defaultSentenceNavigation = false
    public static let defaultSubtitleBottom = true
    public static let defaultSubtitleList = true
    /// On by default: the original machine never toggled this key yet already
    /// had `telemetry.installId` + `telemetry.lastPingDay`.
    public static let defaultTelemetryEnabled = true
    public static let defaultUpdatesAutoCheck = false
    public static let defaultUpdatesAutoDownload = false
    public static let defaultUpdatesAllowSystemNetwork = false
    public static let defaultPlaybackMode = "sequential"
    public static let defaultCacheMode = "followLearning"
    public static let defaultLanguage = "system" // system / en / zh-CN
    public static let defaultThemeMode = "system" // system / light / dark
    public static let defaultAccentColor = "blue"
    public static let defaultTranslationLanguage = "zh-CN"
    public static let defaultSubtitleLanguage = "auto"
    public static let defaultImageCacheMaxBytes = 512 * 1024 * 1024
    public static let defaultShowNetworkSpeed = true
    public static let defaultDanmakuEnabled = true
    public static let defaultDanmakuFontSize = 25
    public static let defaultDanmakuOpacity = 100
    public static let defaultDanmakuArea = 100
    public static let defaultDanmakuSpeed = 1.0
    public static let defaultPlayerSubtitleScale = 1.0
    public static let defaultSidebarWidth = 220.0
    public static let maxSearchHistory = 20

    // MARK: Key contract

    public static let keyVolume = "settings.player.volume"
    public static let keySkipIntro = "settings.player.skipIntro"
    /// 1.1.1 segment skip mode (replaces the 1.0.0 bool `keySkipIntro`; the
    /// original keeps both keys, the old one is ignored).
    public static let keyIntroSkipMode = "settings.player.introSkipMode"
    public static let keyCreditsSkipMode = "settings.player.creditsSkipMode"
    public static let keyShowNetworkSpeed = "settings.player.showNetworkSpeed"
    public static let keyShowAutoTracks = "settings.player.showAutoTracks"
    public static let keyProgressPreview = "settings.player.progressPreview"
    public static let keyPlaybackMode = "settings.player.playbackMode"
    public static let keyCacheMode = "settings.player.cacheMode"
    public static let keyAutoHideControls = "settings.player.autoHideControls"
    public static let keyAdaptAspectRatio = "settings.player.adaptAspectRatio"

    // Danmaku (1.2.0 `settings.danmaku.*`, 13 keys)
    public static let keyDanmakuEnabled = "settings.danmaku.enabled"
    public static let keyDanmakuArea = "settings.danmaku.area"
    public static let keyDanmakuBlockRules = "settings.danmaku.blockRules"
    public static let keyDanmakuConversion = "settings.danmaku.conversion"
    public static let keyDanmakuFontSize = "settings.danmaku.fontSize"
    public static let keyDanmakuOpacity = "settings.danmaku.opacity"
    public static let keyDanmakuShowScroll = "settings.danmaku.showScroll"
    public static let keyDanmakuShowTop = "settings.danmaku.showTop"
    public static let keyDanmakuShowBottom = "settings.danmaku.showBottom"
    public static let keyDanmakuShowFixed = "settings.danmaku.showFixed"
    public static let keyDanmakuShowColored = "settings.danmaku.showColored"
    public static let keyDanmakuSpeed = "settings.danmaku.speed"
    public static let keyDanmakuApis = "settings.danmaku.apis"

    public static let keyLearningEnabled = "settings.learning.enabled"
    public static let keyShowTranslation = "settings.learning.showTranslation"
    public static let keyAutoFullscreen = "settings.player.autoFullscreen"
    public static let keyProxyMode = "settings.proxy.mode"
    public static let keyHoverLookup = "settings.learning.hoverLookup"
    public static let keySentenceNavigation = "settings.learning.sentenceNavigation"
    public static let keySubtitleBottom = "settings.learning.subtitleBottom"
    public static let keySubtitleList = "settings.learning.subtitleList"
    public static let keySubtitleStyle = "settings.learning.subtitleStyle"
    public static let keyTranslationLanguage = "settings.learning.translationLanguage"

    // Player subtitle style (1.2.0 `settings.player.subtitle*`)
    public static let keyPlayerSubtitleScale = "settings.player.subtitleScale"
    public static let keyPlayerSubtitleStyle = "settings.player.subtitleStyle"

    public static let keyPreferredSubtitleLanguage = "settings.subtitles.preferredLanguage"
    public static let keySearchSubtitleLanguage = "settings.subtitles.searchLanguage"

    public static let keyProxyEnabled = "settings.proxy.enabled"
    public static let keyProxyHost = "settings.proxy.host"
    public static let keyProxyPort = "settings.proxy.port"
    public static let keyProxyUsername = "settings.proxy.username"
    /// Listed in the scheme but unconfirmed by static extraction (likely
    /// keychain-backed, like the original); never written to defaults.
    public static let keyProxyPassword = "settings.proxy.password"

    public static let keyLanguage = "settings.language"
    public static let keyThemeMode = "settings.themeMode"
    public static let keyAccentColor = "settings.accentColor"
    public static let keyImageCacheMaxBytes = "settings.imageCache.maxBytes"
    public static let keyTelemetryEnabled = "settings.telemetry.enabled"

    public static let keyUpdatesAutoCheck = "updates.autoCheck"
    public static let keyUpdatesAutoDownload = "updates.autoDownload"
    public static let keyUpdatesAllowSystemNetwork = "updates.allowSystemNetwork"
    public static let keyUpdatesLastCheck = "updates.lastCheck"
    public static let keyUpdatesPendingBuild = "updates.pendingBuild"
    public static let keyUpdatesSkippedBuild = "updates.skippedBuild"

    public static let keyDeviceIdentity = "device.identity"
    public static let keyLicenseInstallation = "license.installation.v1"
    public static let keyTelemetryInstallId = "telemetry.installId"
    public static let keyTelemetryLastPingDay = "telemetry.lastPingDay"

    /// TMDB API key (AOT pool `tmdb.apiKey`; outside `settings.*`, lazy write).
    public static let keyTmdbApiKey = "tmdb.apiKey"

    // Sparkle-owned keys (P5 update shim).
    public static let keySuHasLaunchedBefore = "SUHasLaunchedBefore"
    public static let keySuEnableAutomaticChecks = "SUEnableAutomaticChecks"
    public static let keySuSendProfileInfo = "SUSendProfileInfo"
    public static let keySuLastCheckTime = "SULastCheckTime"
    public static let keySuUpdateGroupIdentifier = "SUUpdateGroupIdentifier"

    /// The 1.2.0 contract set (57 keys).
    public static let keys: [String] = [
        keyVolume,
        keySkipIntro,
        keyIntroSkipMode,
        keyCreditsSkipMode,
        keyShowNetworkSpeed,
        keyShowAutoTracks,
        keyProgressPreview,
        keyPlaybackMode,
        keyCacheMode,
        keyAutoHideControls,
        keyAdaptAspectRatio,
        keyDanmakuEnabled,
        keyDanmakuArea,
        keyDanmakuBlockRules,
        keyDanmakuConversion,
        keyDanmakuFontSize,
        keyDanmakuOpacity,
        keyDanmakuShowScroll,
        keyDanmakuShowTop,
        keyDanmakuShowBottom,
        keyDanmakuShowFixed,
        keyDanmakuShowColored,
        keyDanmakuSpeed,
        keyDanmakuApis,

        "settings.learning.subtitleBottomPercent",
        "settings.player.orientation",
        keyPlayerSubtitleScale,
        keyPlayerSubtitleStyle,
        keyLearningEnabled,
        keyHoverLookup,
        keySentenceNavigation,
        keySubtitleBottom,
        keySubtitleList,
        keySubtitleStyle,
        keyTranslationLanguage,
        keyPreferredSubtitleLanguage,
        keySearchSubtitleLanguage,
        keyProxyEnabled,
        keyProxyHost,
        keyProxyPort,
        keyProxyUsername,
        keyProxyPassword,
        keyLanguage,
        keyThemeMode,
        keyAccentColor,
        keyImageCacheMaxBytes,
        keyTelemetryEnabled,
        keyUpdatesAutoCheck,
        keyUpdatesAutoDownload,
        keyUpdatesAllowSystemNetwork,
        keyUpdatesLastCheck,
        keyUpdatesPendingBuild,
        keyUpdatesSkippedBuild,
        keyDeviceIdentity,
        keyLicenseInstallation,
        keyTelemetryInstallId,
        keyTelemetryLastPingDay,
    ]

    // 1.3.0 appearance / playback / search history / danmaku source memory
    public static let keyInterfaceStyle = "settings.appearance.style"
    public static let keyShowServerCarousel = "settings.appearance.showServerCarousel"
    public static let keySidebarWidth = "settings.appearance.sidebarWidth"
    public static let keyRememberSpeed = "settings.player.rememberSpeed"
    public static let keyPlaybackSpeed = "settings.player.playbackSpeed"
    public static let keyDragToMoveWindow = "settings.player.dragToMoveWindow"
    public static let keyPlayerAlwaysOnTop = "settings.player.alwaysOnTop"
    public static let keySearchHistory = "settings.search.history"
    public static let keyLastDanmakuSource = "settings.danmaku.lastSearchSource"
    public static let keyHomeLayout = "settings.home.layout"
    public static let keyHomeScope = "settings.home.scope"

    /// One-time keychain migration completion marker (not part of the 57-key set).
    public static let keyKeychainMigratedV2 = "keychain.migrated.v2"

    /// The 1.3.0 extension keys (outside the 57-key 1.2.0 contract).
    public static let extensionKeys: [String] = [
        keyInterfaceStyle,
        keyShowServerCarousel,
        keySidebarWidth,
        keyRememberSpeed,
        keyPlaybackSpeed,
        keyDragToMoveWindow,
        keyPlayerAlwaysOnTop,
        keySearchHistory,
        keyLastDanmakuSource,
        keyHomeLayout,
        keyHomeScope,
    ]

    public static let sparkleKeys: [String] = [
        keySuHasLaunchedBefore,
        keySuEnableAutomaticChecks,
        keySuSendProfileInfo,
        keySuLastCheckTime,
        keySuUpdateGroupIdentifier,
    ]

    /// All keys the store knows about (57 contract + 1.3.0 + Sparkle + top-level).
    public static let allKeys: [String] = {
        var out = keys
        out += extensionKeys
        out += sparkleKeys
        out += [keyTmdbApiKey, keyKeychainMigratedV2]
        return Array(NSOrderedSet(array: out)) as? [String] ?? out
    }()

    // MARK: Lifecycle

    public init(backend: PrefsBackend, secrets: SecureStore? = nil) {
        self.backend = backend
        self.secrets = secrets ?? SecureStore()
    }

    /// Open a usable settings store: `UserDefaults` when available, memory
    /// backend otherwise (never blocks startup).
    public static func open(
        backend: PrefsBackend? = nil,
        secrets: SecureStore? = nil
    ) async -> SettingsStore {
        let preferred = backend ?? UserDefaultsPrefsBackend()
        let store = SettingsStore(backend: preferred, secrets: secrets)
        await store.load()
        return store
    }

    /// Whether the store is really backed by `NSUserDefaults`.
    public var isNative: Bool { backend is UserDefaultsPrefsBackend }

    public func load() async {
        let all = await backend.loadAll()
        withLock {
            values = all
            loaded = true
            cachedSubtitleStyle = nil
            cachedPlayerSubtitleStyle = nil
            cachedHomeLayout = nil
            cachedSearchHistory = nil
        }
    }

    public var isLoaded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return loaded
    }

    /// Current raw values (including keys outside `keys`, for diffing).
    public var rawValues: [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    public func raw(_ key: String) -> Any? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    /// Write; a value that did not change is **not** written to the backend.
    public func setValue(_ key: String, _ value: Any?) async {
        let unchanged: Bool = withLock {
            let same = isSameValue(values[key], value)
            if !same {
                if let value {
                    values[key] = value
                } else {
                    values.removeValue(forKey: key)
                }
                invalidateCacheLocked(forKey: key)
            }
            return same
        }
        if unchanged { return }
        await backend.write(key, value)
    }

    public func removeValue(_ key: String) async {
        let present: Bool = withLock {
            let removed = values.removeValue(forKey: key) != nil
            if removed {
                invalidateCacheLocked(forKey: key)
            }
            return removed
        }
        if !present { return }
        await backend.remove(key)
    }

    private func invalidateCacheLocked(forKey key: String) {
        switch key {
        case Self.keySubtitleStyle:
            cachedSubtitleStyle = nil
        case Self.keyPlayerSubtitleStyle:
            cachedPlayerSubtitleStyle = nil
        case Self.keyHomeLayout:
            cachedHomeLayout = nil
        case Self.keySearchHistory:
            cachedSearchHistory = nil
        default:
            break
        }
    }

    /// Scoped lock helper — keeps `NSLock` out of async contexts.
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    public func sync() async {
        await backend.sync()
    }

    // MARK: Value comparison

    /// Dart's `==` semantics for the values these settings hold: `1` and `true`
    /// are different (`int` vs `bool`), while `1` and `1.0` compare equal (`num`).
    private func isSameValue(_ lhs: Any?, _ rhs: Any?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case (nil, _), (_, nil):
            return false
        case let (a as Bool, b as Bool):
            return a == b
        case let (a as NSString, b as NSString):
            return a == b
        case let (a as NSNumber, b as NSNumber):
            // NSNumber bridges both bools and numbers; the bool case is handled
            // above, so compare numerically here.
            return a.doubleValue == b.doubleValue
        default:
            return "\(lhs!)" == "\(rhs!)"
        }
    }

    // MARK: Playback

    public var volume: Double { doubleValue(Self.keyVolume, Self.defaultVolume) }

    /// Volume 0–100 (the original shape). Integral values persist as `Int`.
    public func setVolume(_ value: Double) async {
        let clamped = min(max(value, 0), 100)
        if clamped == clamped.rounded() {
            await setValue(Self.keyVolume, Int(clamped.rounded()))
        } else {
            await setValue(Self.keyVolume, clamped)
        }
    }

    public var skipIntro: Bool { boolValue(Self.keySkipIntro, Self.defaultSkipIntro) }
    public func setSkipIntro(_ value: Bool) async { await setValue(Self.keySkipIntro, value) }

    /// Segment skip mode (1.1.1). Stored as the enum name; default "off",
    /// and the old `skipIntro` bool is deliberately ignored (no soft migration).
    public var introSkipMode: SegmentSkipMode {
        SegmentSkipMode.fromName(stringValue(Self.keyIntroSkipMode, ""))
    }
    public func setIntroSkipMode(_ mode: SegmentSkipMode) async {
        await setValue(Self.keyIntroSkipMode, mode.rawValue)
    }

    public var creditsSkipMode: SegmentSkipMode {
        SegmentSkipMode.fromName(stringValue(Self.keyCreditsSkipMode, ""))
    }
    public func setCreditsSkipMode(_ mode: SegmentSkipMode) async {
        await setValue(Self.keyCreditsSkipMode, mode.rawValue)
    }

    public var showNetworkSpeed: Bool {
        boolValue(Self.keyShowNetworkSpeed, Self.defaultShowNetworkSpeed)
    }
    public func setShowNetworkSpeed(_ value: Bool) async {
        await setValue(Self.keyShowNetworkSpeed, value)
    }

    public var showAutoTracks: Bool { boolValue(Self.keyShowAutoTracks, Self.defaultShowAutoTracks) }
    public func setShowAutoTracks(_ value: Bool) async { await setValue(Self.keyShowAutoTracks, value) }

    public var progressPreview: Bool { boolValue(Self.keyProgressPreview, Self.defaultProgressPreview) }
    public func setProgressPreview(_ value: Bool) async { await setValue(Self.keyProgressPreview, value) }

    public var autoHideControls: Bool { boolValue(Self.keyAutoHideControls, Self.defaultAutoHideControls) }
    public func setAutoHideControls(_ value: Bool) async { await setValue(Self.keyAutoHideControls, value) }

    public var adaptAspectRatio: Bool { boolValue(Self.keyAdaptAspectRatio, Self.defaultAdaptAspectRatio) }
    public func setAdaptAspectRatio(_ value: Bool) async { await setValue(Self.keyAdaptAspectRatio, value) }

    public var playbackMode: String { stringValue(Self.keyPlaybackMode, Self.defaultPlaybackMode) }
    public func setPlaybackMode(_ value: String) async { await setValue(Self.keyPlaybackMode, value) }

    public var playbackModeValue: PlaybackMode { PlaybackMode.fromWire(playbackMode) }
    public func setPlaybackModeValue(_ value: PlaybackMode) async {
        await setValue(Self.keyPlaybackMode, value.wire)
    }

    public var cacheMode: String { stringValue(Self.keyCacheMode, Self.defaultCacheMode) }
    public func setCacheMode(_ value: String) async { await setValue(Self.keyCacheMode, value) }

    public var cacheModeValue: PlayerCacheMode { PlayerCacheMode.fromWire(cacheMode) }
    public func setCacheModeValue(_ value: PlayerCacheMode) async {
        await setValue(Self.keyCacheMode, value.wire)
    }

    // MARK: Danmaku (1.2.0)

    public var danmakuEnabled: Bool { boolValue(Self.keyDanmakuEnabled, Self.defaultDanmakuEnabled) }
    public func setDanmakuEnabled(_ value: Bool) async { await setValue(Self.keyDanmakuEnabled, value) }

    public var danmakuFontSize: Int {
        min(max(intValue(Self.keyDanmakuFontSize, Self.defaultDanmakuFontSize), 12), 72)
    }
    public func setDanmakuFontSize(_ value: Int) async {
        await setValue(Self.keyDanmakuFontSize, min(max(value, 12), 72))
    }

    public var danmakuOpacity: Int {
        min(max(intValue(Self.keyDanmakuOpacity, Self.defaultDanmakuOpacity), 0), 100)
    }
    public func setDanmakuOpacity(_ value: Int) async {
        await setValue(Self.keyDanmakuOpacity, min(max(value, 0), 100))
    }

    public var danmakuArea: Int {
        min(max(intValue(Self.keyDanmakuArea, Self.defaultDanmakuArea), 25), 100)
    }
    public func setDanmakuArea(_ value: Int) async {
        await setValue(Self.keyDanmakuArea, min(max(value, 25), 100))
    }

    public var danmakuSpeed: Double {
        min(max(doubleValue(Self.keyDanmakuSpeed, Self.defaultDanmakuSpeed), 0.5), 2.0)
    }
    public func setDanmakuSpeed(_ value: Double) async {
        await setValue(Self.keyDanmakuSpeed, min(max(value, 0.5), 2.0))
    }

    /// Newline-separated API list (empty = built-in default source).
    public var danmakuApis: String { stringValue(Self.keyDanmakuApis, "") }
    public func setDanmakuApis(_ value: String) async { await setValue(Self.keyDanmakuApis, value) }

    public var danmakuBlockRules: String { stringValue(Self.keyDanmakuBlockRules, "") }
    public func setDanmakuBlockRules(_ value: String) async {
        await setValue(Self.keyDanmakuBlockRules, value)
    }

    public var danmakuConversion: Bool { boolValue(Self.keyDanmakuConversion, false) }
    public func setDanmakuConversion(_ value: Bool) async { await setValue(Self.keyDanmakuConversion, value) }

    public var danmakuShowScroll: Bool { boolValue(Self.keyDanmakuShowScroll, true) }
    public func setDanmakuShowScroll(_ value: Bool) async { await setValue(Self.keyDanmakuShowScroll, value) }

    public var danmakuShowTop: Bool { boolValue(Self.keyDanmakuShowTop, true) }
    public func setDanmakuShowTop(_ value: Bool) async { await setValue(Self.keyDanmakuShowTop, value) }

    public var danmakuShowBottom: Bool { boolValue(Self.keyDanmakuShowBottom, true) }
    public func setDanmakuShowBottom(_ value: Bool) async { await setValue(Self.keyDanmakuShowBottom, value) }

    public var danmakuShowFixed: Bool { boolValue(Self.keyDanmakuShowFixed, true) }
    public func setDanmakuShowFixed(_ value: Bool) async { await setValue(Self.keyDanmakuShowFixed, value) }

    public var danmakuShowColored: Bool { boolValue(Self.keyDanmakuShowColored, true) }
    public func setDanmakuShowColored(_ value: Bool) async { await setValue(Self.keyDanmakuShowColored, value) }

    // MARK: Learning

    public var learningEnabled: Bool { boolValue(Self.keyLearningEnabled, Self.defaultLearningEnabled) }
    public func setLearningEnabled(_ value: Bool) async { await setValue(Self.keyLearningEnabled, value) }

    public var hoverLookup: Bool { boolValue(Self.keyHoverLookup, Self.defaultHoverLookup) }
    public func setHoverLookup(_ value: Bool) async { await setValue(Self.keyHoverLookup, value) }

    public var sentenceNavigation: Bool { boolValue(Self.keySentenceNavigation, Self.defaultSentenceNavigation) }
    public func setSentenceNavigation(_ value: Bool) async { await setValue(Self.keySentenceNavigation, value) }

    public var subtitleBottom: Bool { boolValue(Self.keySubtitleBottom, Self.defaultSubtitleBottom) }
    public func setSubtitleBottom(_ value: Bool) async { await setValue(Self.keySubtitleBottom, value) }

    public var subtitleList: Bool { boolValue(Self.keySubtitleList, Self.defaultSubtitleList) }
    public func setSubtitleList(_ value: Bool) async { await setValue(Self.keySubtitleList, value) }

    public var subtitleStyle: String { stringValue(Self.keySubtitleStyle, "") }
    public func setSubtitleStyle(_ value: String) async { await setValue(Self.keySubtitleStyle, value) }

    /// Learner subtitle style (single JSON string key, fixed key order).
    public var subtitleStyleValue: SubtitleStyle {
        withLock {
            let raw = stringValueUnlocked(Self.keySubtitleStyle, "")
            if let cached = cachedSubtitleStyle, cached.raw == raw {
                return cached.value
            }
            let decoded = SubtitleStyle.decode(raw)
            cachedSubtitleStyle = (raw, decoded)
            return decoded
        }
    }
    public func setSubtitleStyleValue(_ value: SubtitleStyle) async {
        await setValue(Self.keySubtitleStyle, value.encode())
    }

    /// "Extensions → Subtitle style → Reset to defaults".
    public func resetSubtitleStyle() async { await setSubtitleStyleValue(SubtitleStyle.fallback) }

    // MARK: Player subtitle style (1.2.0)

    public var playerSubtitleScale: Double {
        let raw = doubleValue(Self.keyPlayerSubtitleScale, Self.defaultPlayerSubtitleScale)
        return min(max(raw, PlayerSubtitleStyle.minScale), PlayerSubtitleStyle.maxScale)
    }
    public func setPlayerSubtitleScale(_ value: Double) async {
        await setValue(
            Self.keyPlayerSubtitleScale,
            min(max(value, PlayerSubtitleStyle.minScale), PlayerSubtitleStyle.maxScale)
        )
    }

    public var playerSubtitleStyle: String { stringValue(Self.keyPlayerSubtitleStyle, "") }

    /// Player subtitle style (single JSON key).
    public var playerSubtitleStyleValue: PlayerSubtitleStyle {
        withLock {
            let raw = stringValueUnlocked(Self.keyPlayerSubtitleStyle, "")
            if let cached = cachedPlayerSubtitleStyle, cached.raw == raw {
                return cached.value
            }
            let decoded = PlayerSubtitleStyle.decode(raw)
            cachedPlayerSubtitleStyle = (raw, decoded)
            return decoded
        }
    }
    public func setPlayerSubtitleStyleValue(_ value: PlayerSubtitleStyle) async {
        await setValue(Self.keyPlayerSubtitleStyle, value.encode())
    }

    /// "Player subtitle style → Reset to defaults".
    public func resetPlayerSubtitleStyle() async {
        await setPlayerSubtitleStyleValue(PlayerSubtitleStyle.fallback)
    }

    public var translationLanguage: String {
        stringValue(Self.keyTranslationLanguage, Self.defaultTranslationLanguage)
    }
    public func setTranslationLanguage(_ value: String) async {
        await setValue(Self.keyTranslationLanguage, value)
    }

    // MARK: Subtitles

    public var preferredSubtitleLanguage: String {
        stringValue(Self.keyPreferredSubtitleLanguage, Self.defaultSubtitleLanguage)
    }
    public func setPreferredSubtitleLanguage(_ value: String) async {
        await setValue(Self.keyPreferredSubtitleLanguage, value)
    }

    public var preferredSubtitleLanguageValue: SubtitleLanguage {
        SubtitleLanguage.fromWire(preferredSubtitleLanguage)
    }
    public func setPreferredSubtitleLanguageValue(_ value: SubtitleLanguage) async {
        await setValue(Self.keyPreferredSubtitleLanguage, value.wire)
    }

    public var searchSubtitleLanguage: String {
        stringValue(Self.keySearchSubtitleLanguage, Self.defaultSubtitleLanguage)
    }
    public func setSearchSubtitleLanguage(_ value: String) async {
        await setValue(Self.keySearchSubtitleLanguage, value)
    }

    public var autoFullscreen: Bool { boolValue(Self.keyAutoFullscreen, false) }
    public func setAutoFullscreen(_ value: Bool) async { await setValue(Self.keyAutoFullscreen, value) }

    public var showTranslation: Bool { boolValue(Self.keyShowTranslation, true) }
    public func setShowTranslation(_ value: Bool) async { await setValue(Self.keyShowTranslation, value) }

    // MARK: Proxy

    public var proxyMode: ProxyMode {
        ProxyMode.fromWire(stringOrNil(Self.keyProxyMode), legacyEnabled: proxyEnabled)
    }
    public func setProxyMode(_ mode: ProxyMode) async {
        await setValue(Self.keyProxyMode, mode.wire)
        await setValue(Self.keyProxyEnabled, mode == .custom)
    }

    public var proxyEnabled: Bool { boolValue(Self.keyProxyEnabled, false) }
    public func setProxyEnabled(_ value: Bool) async { await setValue(Self.keyProxyEnabled, value) }

    public var proxyHost: String { stringValue(Self.keyProxyHost, "") }
    public func setProxyHost(_ value: String) async { await setValue(Self.keyProxyHost, value) }

    public var proxyPort: Int { intValue(Self.keyProxyPort, 0) }
    public func setProxyPort(_ value: Int) async { await setValue(Self.keyProxyPort, value) }

    public var proxyUsername: String { stringValue(Self.keyProxyUsername, "") }
    public func setProxyUsername(_ value: String) async { await setValue(Self.keyProxyUsername, value) }

    /// The proxy password lives in the keychain (the key name is the account).
    public func proxyPassword() async -> String {
        await secrets.read(Self.keyProxyPassword) ?? ""
    }

    public func setProxyPassword(_ value: String) async throws {
        try await secrets.write(Self.keyProxyPassword, value)
    }

    // MARK: General

    public var language: String { stringValue(Self.keyLanguage, Self.defaultLanguage) }
    public func setLanguage(_ value: String) async { await setValue(Self.keyLanguage, value) }

    public var uiLanguage: AppLanguage { AppLanguage.fromWire(language) }
    public func setUiLanguage(_ value: AppLanguage) async { await setValue(Self.keyLanguage, value.wire) }

    public var themeMode: String { stringValue(Self.keyThemeMode, Self.defaultThemeMode) }
    public func setThemeMode(_ value: String) async { await setValue(Self.keyThemeMode, value) }

    public var uiThemeMode: AppThemeMode { AppThemeMode.fromWire(themeMode) }
    public func setUiThemeMode(_ value: AppThemeMode) async { await setValue(Self.keyThemeMode, value.wire) }

    public var accentColor: String { stringValue(Self.keyAccentColor, Self.defaultAccentColor) }
    public func setAccentColor(_ value: String) async { await setValue(Self.keyAccentColor, value) }

    public var uiAccentColor: AccentColor { AccentColor.fromWire(accentColor) }
    public func setUiAccentColor(_ value: AccentColor) async { await setValue(Self.keyAccentColor, value.wire) }

    public var imageCacheMaxBytes: Int { intValue(Self.keyImageCacheMaxBytes, Self.defaultImageCacheMaxBytes) }
    public func setImageCacheMaxBytes(_ value: Int) async {
        await setValue(Self.keyImageCacheMaxBytes, value)
    }

    public var telemetryEnabled: Bool { boolValue(Self.keyTelemetryEnabled, Self.defaultTelemetryEnabled) }
    public func setTelemetryEnabled(_ value: Bool) async { await setValue(Self.keyTelemetryEnabled, value) }

    // MARK: Updates

    public var updatesAutoCheck: Bool { boolValue(Self.keyUpdatesAutoCheck, Self.defaultUpdatesAutoCheck) }
    public func setUpdatesAutoCheck(_ value: Bool) async { await setValue(Self.keyUpdatesAutoCheck, value) }

    public var updatesAutoDownload: Bool {
        boolValue(Self.keyUpdatesAutoDownload, Self.defaultUpdatesAutoDownload)
    }
    public func setUpdatesAutoDownload(_ value: Bool) async {
        await setValue(Self.keyUpdatesAutoDownload, value)
    }

    public var updatesAllowSystemNetwork: Bool {
        boolValue(Self.keyUpdatesAllowSystemNetwork, Self.defaultUpdatesAllowSystemNetwork)
    }
    public func setUpdatesAllowSystemNetwork(_ value: Bool) async {
        await setValue(Self.keyUpdatesAllowSystemNetwork, value)
    }

    /// `updates.lastCheck` (ISO-8601 UTC string).
    public var updatesLastCheck: Date? {
        let raw = stringValue(Self.keyUpdatesLastCheck, "")
        return raw.isEmpty ? nil : SettingsStore.parseISO8601(raw)
    }
    public func setUpdatesLastCheck(_ value: Date) async {
        await setValue(Self.keyUpdatesLastCheck, Self.iso8601String(value))
    }

    public var updatesPendingBuild: String? { nonEmptyString(Self.keyUpdatesPendingBuild) }
    public func setUpdatesPendingBuild(_ build: String?) async {
        if let build {
            await setValue(Self.keyUpdatesPendingBuild, build)
        } else {
            await removeValue(Self.keyUpdatesPendingBuild)
        }
    }

    public var updatesSkippedBuild: String? { nonEmptyString(Self.keyUpdatesSkippedBuild) }
    public func setUpdatesSkippedBuild(_ build: String?) async {
        if let build {
            await setValue(Self.keyUpdatesSkippedBuild, build)
        } else {
            await removeValue(Self.keyUpdatesSkippedBuild)
        }
    }

    // MARK: Device / license / telemetry

    public var deviceIdentity: String? { nonEmptyString(Self.keyDeviceIdentity) }
    public func setDeviceIdentity(_ value: String) async { await setValue(Self.keyDeviceIdentity, value) }

    public var telemetryInstallId: String? { nonEmptyString(Self.keyTelemetryInstallId) }
    public func setTelemetryInstallId(_ value: String) async {
        await setValue(Self.keyTelemetryInstallId, value)
    }

    public var telemetryLastPingDay: String? { nonEmptyString(Self.keyTelemetryLastPingDay) }
    public func setTelemetryLastPingDay(_ value: String) async {
        await setValue(Self.keyTelemetryLastPingDay, value)
    }

    // MARK: Scrape

    public var tmdbApiKey: String? { nonEmptyString(Self.keyTmdbApiKey) }
    public func setTmdbApiKey(_ key: String?) async {
        if let key, !key.isEmpty {
            await setValue(Self.keyTmdbApiKey, key)
        } else {
            await removeValue(Self.keyTmdbApiKey)
        }
    }

    public var licenseInstallation: String? { nonEmptyString(Self.keyLicenseInstallation) }
    public func setLicenseInstallation(_ value: String) async {
        await setValue(Self.keyLicenseInstallation, value)
    }

    // MARK: Sparkle (P5 update shim)

    public var suHasLaunchedBefore: Bool? { optBool(Self.keySuHasLaunchedBefore) }
    public func setSuHasLaunchedBefore(_ value: Bool) async {
        await setValue(Self.keySuHasLaunchedBefore, value)
    }

    public var suEnableAutomaticChecks: Bool? { optBool(Self.keySuEnableAutomaticChecks) }
    public func setSuEnableAutomaticChecks(_ value: Bool) async {
        await setValue(Self.keySuEnableAutomaticChecks, value)
    }

    public var suSendProfileInfo: Bool? { optBool(Self.keySuSendProfileInfo) }
    public func setSuSendProfileInfo(_ value: Bool) async {
        await setValue(Self.keySuSendProfileInfo, value)
    }

    /// `SUUpdateGroupIdentifier`: the original stores an int (853856695).
    public var suUpdateGroupIdentifier: Int? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = values[Self.keySuUpdateGroupIdentifier] else { return nil }
        if let n = value as? NSNumber, isCFBoolean(n) { return nil }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }
    public func setSuUpdateGroupIdentifier(_ value: Int) async {
        await setValue(Self.keySuUpdateGroupIdentifier, value)
    }

    /// `SULastCheckTime`: Sparkle date form `2026-10-15 01:12:08 +0000` (UTC).
    public var suLastCheckTime: Date? {
        let raw = stringValue(Self.keySuLastCheckTime, "")
        guard !raw.isEmpty else { return nil }
        // Sparkle form `2026-10-15 01:12:08 +0000` (UTC) or an ISO-8601 variant.
        return SettingsStore.parseISO8601(raw)
    }
    public func setSuLastCheckTime(_ value: Date) async {
        await setValue(Self.keySuLastCheckTime, Self.sparkleDate(value))
    }

    /// The NSDate rendering in `defaults read` (UTC).
    public static func sparkleDate(_ value: Date) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: value)
        return String(
            format: "%04d-%02d-%02d %02d:%02d:%02d +0000",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }

    /// `2026-10-15T01:12:08.588896Z` (Dart `DateTime.toUtc().toIso8601String()`).
    static func iso8601String(_ value: Date) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = utc.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: value)
            // A `Date` has sub-millisecond precision stored as a double; round
            // the nanoseconds to the nearest microsecond the way Dart prints it.
        let micros = Int((Double(c.nanosecond ?? 0) / 1000.0).rounded())
        let normalized = micros >= 1_000_000 ? 999_999 : micros
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%06dZ",
            c.year ?? 0, c.month ?? 0, c.day ?? 0,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0, normalized
        )
    }

    /// Parse both the full ISO form and the Sparkle `+0000` date form.
    static func parseISO8601(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return ISO8601Parser.parse(trimmed)
    }

    /// Missing → nil; 0/1, bool and the strings "0"/"1"/"true"/"false" all read back.
    private func optBool(_ key: String) -> Bool? {
        lock.lock()
        let value = values[key]
        lock.unlock()
        guard let value else { return nil }
        if let n = value as? NSNumber {
            return isCFBoolean(n) ? n.boolValue : (n.doubleValue != 0)
        }
        if let s = value as? String {
            if s == "1" || s.lowercased() == "true" { return true }
            if s == "0" || s.lowercased() == "false" { return false }
        }
        return nil
    }

    // MARK: 1.3.0 appearance / playback / search history / danmaku source memory

    public var interfaceStyle: InterfaceStyle {
        InterfaceStyle.fromWire(stringOrNil(Self.keyInterfaceStyle))
    }
    public func setInterfaceStyle(_ style: InterfaceStyle) async {
        await setValue(Self.keyInterfaceStyle, style.wire)
    }

    public var showServerCarousel: Bool { boolValue(Self.keyShowServerCarousel, true) }
    /// Setting the carousel toggle also mirrors the hero source in
    /// `settings.home.layout` (off ↔ featured) when a layout exists.
    public func setShowServerCarousel(_ value: Bool) async {
        await setValue(Self.keyShowServerCarousel, value)
        guard let rawLayout = stringOrNil(Self.keyHomeLayout), !rawLayout.isEmpty else { return }
        let decoded = HomeLayoutConfig.decode(rawLayout)
        if !value, decoded.heroSource != .off {
            await setValue(Self.keyHomeLayout, decoded.copyWith(heroSource: .off).encode())
        } else if value, decoded.heroSource == .off {
            await setValue(Self.keyHomeLayout, decoded.copyWith(heroSource: .featured).encode())
        }
    }

    /// Home layout preference (outside the 57-key contract).
    public var homeLayout: HomeLayoutConfig {
        let (decoded, showCarousel) = withLock { () -> (HomeLayoutConfig, Bool) in
            let raw = stringOrNilUnlocked(Self.keyHomeLayout)
            let parsed: HomeLayoutConfig
            if let cached = cachedHomeLayout, cached.raw == raw {
                parsed = cached.value
            } else {
                parsed = HomeLayoutConfig.decode(raw)
                cachedHomeLayout = (raw, parsed)
            }
            return (parsed, boolValueUnlocked(Self.keyShowServerCarousel, true))
        }
        if !showCarousel, decoded.heroSource != .off {
            return decoded.copyWith(heroSource: .off)
        }
        return decoded
    }

    public func setHomeLayout(_ config: HomeLayoutConfig) async {
        await setValue(Self.keyHomeLayout, config.encode())
        await setValue(Self.keyShowServerCarousel, config.heroSource != .off)
    }

    /// Last selected aggregate home scope (`all` / `local` / `<serverSourceId>`).
    public var homeScope: String { stringValue(Self.keyHomeScope, "all") }
    public func setHomeScope(_ value: String) async { await setValue(Self.keyHomeScope, value) }

    public var keychainMigratedV2: Bool { boolValue(Self.keyKeychainMigratedV2, false) }
    public func setKeychainMigratedV2(_ value: Bool) async {
        await setValue(Self.keyKeychainMigratedV2, value)
    }

    public var sidebarWidth: Double {
        min(max(doubleValue(Self.keySidebarWidth, Self.defaultSidebarWidth), 170.0), 340.0)
    }
    public func setSidebarWidth(_ value: Double) async {
        await setValue(Self.keySidebarWidth, min(max(value, 170.0), 340.0))
    }

    public var rememberSpeed: Bool { boolValue(Self.keyRememberSpeed, true) }
    public func setRememberSpeed(_ value: Bool) async { await setValue(Self.keyRememberSpeed, value) }

    public var playbackSpeed: Double {
        min(max(doubleValue(Self.keyPlaybackSpeed, 1.0), 0.5), 4.0)
    }
    public func setPlaybackSpeed(_ value: Double) async {
        await setValue(Self.keyPlaybackSpeed, min(max(value, 0.5), 4.0))
    }

    public var dragToMoveWindow: Bool { boolValue(Self.keyDragToMoveWindow, true) }
    public func setDragToMoveWindow(_ value: Bool) async {
        await setValue(Self.keyDragToMoveWindow, value)
    }

    public var playerAlwaysOnTop: Bool { boolValue(Self.keyPlayerAlwaysOnTop, false) }
    public func setPlayerAlwaysOnTop(_ value: Bool) async {
        await setValue(Self.keyPlayerAlwaysOnTop, value)
    }

    public var lastDanmakuSource: String { stringValue(Self.keyLastDanmakuSource, "") }
    public func setLastDanmakuSource(_ value: String) async {
        await setValue(Self.keyLastDanmakuSource, value)
    }

    /// Shared global / per-server search history (max 20, newest first).
    public var searchHistory: [String] {
        withLock {
            let raw = stringValueUnlocked(Self.keySearchHistory, "")
            if let cached = cachedSearchHistory, cached.raw == raw {
                return cached.value
            }
            let parsed: [String]
            if raw.isEmpty {
                parsed = []
            } else if let data = raw.data(using: .utf8),
                      let decoded = try? JSONSerialization.jsonObject(with: data),
                      let list = decoded as? [Any] {
                parsed = list
                    .map { "\($0)".trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .prefix(Self.maxSearchHistory)
                    .map { $0 }
            } else {
                parsed = []
            }
            cachedSearchHistory = (raw, parsed)
            return parsed
        }
    }

    public func addSearchHistory(_ query: String) async {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var list = searchHistory.filter { $0 != clean }
        list.insert(clean, at: 0)
        if list.count > Self.maxSearchHistory {
            list.removeSubrange(Self.maxSearchHistory..<list.count)
        }
        await setValue(Self.keySearchHistory, encodeJSONStringList(list))
    }

    public func removeSearchHistory(_ query: String) async {
        let list = searchHistory.filter { $0 != query }
        await setValue(Self.keySearchHistory, encodeJSONStringList(list))
    }

    public func clearSearchHistory() async {
        await setValue(Self.keySearchHistory, "[]")
    }

    // MARK: Typed reads

    /// Dart's `bool` coercion: bools, non-zero numbers, "1"/"true" strings.
    private func boolValue(_ key: String, _ fallback: Bool) -> Bool {
        withLock { boolValueUnlocked(key, fallback) }
    }

    private func boolValueUnlocked(_ key: String, _ fallback: Bool) -> Bool {
        guard let value = values[key] else { return fallback }
        if let n = value as? NSNumber {
            return isCFBoolean(n) ? n.boolValue : (n.doubleValue != 0)
        }
        if let s = value as? String { return s == "1" || s.lowercased() == "true" }
        return fallback
    }

    private func intValue(_ key: String, _ fallback: Int) -> Int {
        lock.lock()
        let value = values[key]
        lock.unlock()
        guard let value else { return fallback }
        if let n = value as? NSNumber {
            return isCFBoolean(n) ? (n.boolValue ? 1 : 0) : n.intValue
        }
        if let s = value as? String { return Int(s) ?? fallback }
        return fallback
    }

    private func doubleValue(_ key: String, _ fallback: Double) -> Double {
        lock.lock()
        let value = values[key]
        lock.unlock()
        guard let value else { return fallback }
        if let n = value as? NSNumber {
            return isCFBoolean(n) ? (n.boolValue ? 1 : 0) : n.doubleValue
        }
        if let s = value as? String { return Double(s) ?? fallback }
        return fallback
    }

    private func stringValue(_ key: String, _ fallback: String) -> String {
        withLock { stringValueUnlocked(key, fallback) }
    }

    private func stringValueUnlocked(_ key: String, _ fallback: String) -> String {
        guard let value = values[key] else { return fallback }
        if let string = value as? String { return string }
        return "\(value)"
    }

    private func stringOrNil(_ key: String) -> String? {
        withLock { stringOrNilUnlocked(key) }
    }

    private func stringOrNilUnlocked(_ key: String) -> String? {
        guard let value = values[key] else { return nil }
        if let string = value as? String { return string }
        return "\(value)"
    }

    private func nonEmptyString(_ key: String) -> String? {
        let value = stringValue(key, "")
        return value.isEmpty ? nil : value
    }
}

/// Thread-safe cached date formatters for `SettingsStore.parseISO8601`.
private enum ISO8601Parser {
    private static let lock = NSLock()

    private static let sparkleFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return formatter
    }()

    private nonisolated(unsafe) static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private nonisolated(unsafe) static let isoPlain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let plainFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter
    }()

    static func parse(_ trimmed: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        if trimmed.contains(" ") {
            if let date = sparkleFormatter.date(from: trimmed) { return date }
        }
        if trimmed.contains(".") {
            if let date = isoFractional.date(from: trimmed) { return date }
        }
        if let date = isoPlain.date(from: trimmed) { return date }
        if let date = isoFractional.date(from: trimmed) { return date }
        if let date = sparkleFormatter.date(from: trimmed) { return date }
        return plainFormatter.date(from: trimmed)
    }
}

/// JSON array of strings matching Dart's `jsonEncode(List<String>)`.
private func encodeJSONStringList(_ list: [String]) -> String {
    "[" + list.map { encodeJSONString($0) }.joined(separator: ",") + "]"
}
