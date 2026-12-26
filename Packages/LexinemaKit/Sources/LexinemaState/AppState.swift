import Foundation
import LexinemaCore
import LexinemaDanmaku
import LexinemaDatabase
import LexinemaLearning
import LexinemaPlayback
import LexinemaScraper
import LexinemaSources
import Observation

// MARK: - UI Events & Storage Usage

/// Discrete cross-window UI events emitted by menus, LaunchServices, or shortcuts.
public enum AppUiEvent: Sendable, Equatable {
    case openSettings
    case checkUpdates
    case quickSearch
    case openFiles([String])
    case navigateSidebar(String)
}

/// Snapshot of disk space consumed by caches inside `supportDirectory`.
public struct StorageUsageSummary: Sendable, Equatable {
    public let imageCacheBytes: Int
    public let playbackCacheBytes: Int
    public let translationCacheBytes: Int
    public let dictionaryCount: Int

    public init(
        imageCacheBytes: Int,
        playbackCacheBytes: Int,
        translationCacheBytes: Int,
        dictionaryCount: Int
    ) {
        self.imageCacheBytes = imageCacheBytes
        self.playbackCacheBytes = playbackCacheBytes
        self.translationCacheBytes = translationCacheBytes
        self.dictionaryCount = dictionaryCount
    }

    public var totalBytes: Int {
        imageCacheBytes + playbackCacheBytes + translationCacheBytes
    }
}

// MARK: - Root AppState

/// Root application coordinator assembling all domain stores, services, and
/// fine-grained `@Observable @MainActor` state objects.
///
/// Inject temporary `supportDirectoryOverride`, `MemoryPrefsBackend`,
/// `MemoryKeychainBackend`, and `RecordingWindowHost` in tests to stay 100%
/// offline and isolated from user data.
@Observable
@MainActor
public final class AppState {
    public static let bundleSupportFolderName = "app.lexinema.lexinema"
    public static let legacySupportFolderName = "app.vidzer.vidzerClone"
    public static let quitTimeoutNanoseconds: UInt64 = 800_000_000

    // MARK: - Lifecycle observable state

    public private(set) var isBootstrapped = false
    public private(set) var lastBootstrapError: String?
    public private(set) var pendingOpenFiles: [String] = []
    public var lastUiEvent: AppUiEvent?

    // MARK: - Core infrastructure

    @ObservationIgnored public let supportDirectory: URL
    @ObservationIgnored private let usesDefaultSupportDirectory: Bool
    @ObservationIgnored public let log: AppLog
    @ObservationIgnored public let database: LexinemaDatabase
    @ObservationIgnored public let imageCache: ImageCacheService
    @ObservationIgnored public let secureStore: SecureStore
    @ObservationIgnored public let settingsStore: SettingsStore
    @ObservationIgnored public let settings: SettingsModel
    @ObservationIgnored public let proxyService: ProxyService
    @ObservationIgnored public let deviceIdentity: DeviceIdentityStore
    @ObservationIgnored public let telemetry: TelemetryService
    @ObservationIgnored public let updates: UpdateService
    @ObservationIgnored public let fileBridge: FileBridgeServer
    @ObservationIgnored public let playbackCache: PlaybackCache
    @ObservationIgnored public let mediaServerClients: MediaServerClients
    @ObservationIgnored public let mediaServers: MediaServerRegistry
    @ObservationIgnored public let catalogService: RemoteMediaCatalogService

    // MARK: - Fine-grained domain state objects

    public let sources: SourcesState
    public let playbackQueue: PlaybackQueueState
    public let library: LibraryState

    // MARK: - Learning, Subtitles & Repositories

    @ObservationIgnored public let dictionary: DictionaryService
    @ObservationIgnored public let translator: SubtitleTranslator
    @ObservationIgnored public let translationPrefetch: SubtitleTranslationPrefetch
    @ObservationIgnored public let tts: MicrosoftTts
    @ObservationIgnored public let embeddedSubtitles: EmbeddedSubtitleReader
    @ObservationIgnored public let languageDetector: LanguageDetectorService
    @ObservationIgnored public let segmentLookup: MediaSegmentLookup

    @ObservationIgnored public let trackSelections: TrackSelectionsRepository
    @ObservationIgnored public let subtitleTrackLanguages: SubtitleTrackLanguagesRepository
    @ObservationIgnored public let externalSubtitles: ExternalSubtitlesRepository
    @ObservationIgnored public let danmakuSelections: DanmakuSelectionsRepository
    @ObservationIgnored public let learningCache: LearningCacheRepository

    @ObservationIgnored public let windowHost: any WindowHost
    @ObservationIgnored public let httpTransport: any HTTPTransport

    // MARK: - Initialization

    public init(
        supportDirectoryOverride: URL? = nil,
        prefsBackend: (any PrefsBackend)? = nil,
        keychainBackend: (any KeychainBackend)? = nil,
        windowHost: (any WindowHost)? = nil,
        httpTransport: (any HTTPTransport)? = nil,
        systemProxyReader: (@Sendable () -> ProxySettings)? = nil,
        videoSizeProbe: (any VideoSizeProbe)? = nil,
        updateClient: URLSession? = nil,
        updateBundlePath: String? = nil
    ) throws {
        let usesDefault = (supportDirectoryOverride == nil)
        let supportDir = supportDirectoryOverride ?? Self.defaultSupportDirectory()
        self.usesDefaultSupportDirectory = usesDefault
        self.supportDirectory = supportDir

        if usesDefault {
            Self.migrateLegacySupportDirectoryIfNeeded(to: supportDir)
        }
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

        let appLog = AppLog.start(supportDirectory: supportDir)
        self.log = appLog

        let dbPath = supportDir.appendingPathComponent("lexinema.sqlite").path
        let db = try LexinemaDatabase.open(dbPath)
        self.database = db

        let resolvedSecrets = SecureStore(backend: keychainBackend ?? SecurityFrameworkKeychainBackend())
        self.secureStore = resolvedSecrets

        let resolvedBackend = prefsBackend ?? UserDefaultsPrefsBackend()
        let resolvedSettingsStore = SettingsStore(backend: resolvedBackend, secrets: resolvedSecrets)
        self.settingsStore = resolvedSettingsStore

        let resolvedProxyService = ProxyService(
            systemReader: systemProxyReader ?? ProxyService.readCFNetworkProxySettings
        )
        self.proxyService = resolvedProxyService

        let resolvedSettings = SettingsModel(
            store: resolvedSettingsStore,
            secrets: resolvedSecrets,
            proxyService: resolvedProxyService
        )
        self.settings = resolvedSettings

        let imgCache = ImageCacheService(
            supportDir: supportDir,
            settings: resolvedSettingsStore,
            maxBytes: resolvedSettingsStore.imageCacheMaxBytes
        )
        self.imageCache = imgCache

        self.deviceIdentity = DeviceIdentityStore(settings: resolvedSettingsStore)
        self.telemetry = TelemetryService(settings: resolvedSettingsStore)
        self.updates = UpdateService(
            settings: resolvedSettingsStore,
            log: appLog,
            client: updateClient,
            bundlePath: updateBundlePath,
            stagingDirOverride: supportDir.appendingPathComponent("updates/staging").path
        )

        let resolvedTransport = httpTransport ?? URLSessionHTTPTransport()
        self.httpTransport = resolvedTransport

        let bridge = FileBridgeServer(log: appLog)
        self.fileBridge = bridge

        let cache = PlaybackCache(log: appLog)
        self.playbackCache = cache

        let proxyBox = ProxySnapshotBox(resolvedSettings.effectiveProxy())
        let clients = MediaServerClients(
            proxy: resolvedSettings.effectiveProxy(),
            proxyResolver: { proxyBox.get() },
            log: appLog
        )
        self.mediaServerClients = clients

        let registry = MediaServerRegistry()
        self.mediaServers = registry

        let catalog = RemoteMediaCatalogService()
        self.catalogService = catalog

        let resolvedHost = windowHost ?? NoopWindowHost()
        self.windowHost = resolvedHost

        // Repositories
        let sourcesRepo = SourcesRepository(db)
        let mediaRepo = MediaRepository(db)
        let scrapeRepo = ScrapeQueueRepository(db)
        let remoteFavRepo = RemoteFavoritesRepository(db)
        self.trackSelections = TrackSelectionsRepository(db)
        self.subtitleTrackLanguages = SubtitleTrackLanguagesRepository(db)
        self.externalSubtitles = ExternalSubtitlesRepository(db)
        self.danmakuSelections = DanmakuSelectionsRepository(db)
        let learnRepo = LearningCacheRepository(db)
        self.learningCache = learnRepo

        // Learning / Subtitle services
        self.dictionary = DictionaryService(repository: learnRepo, log: appLog)
        let subtitleTranslator = SubtitleTranslator(repository: learnRepo, transport: resolvedTransport, log: appLog)
        self.translator = subtitleTranslator
        self.translationPrefetch = SubtitleTranslationPrefetch(translator: subtitleTranslator)
        self.tts = MicrosoftTts(log: appLog, httpTransport: resolvedTransport)
        self.embeddedSubtitles = EmbeddedSubtitleReader()
        self.languageDetector = LanguageDetectorService()
        self.segmentLookup = MediaSegmentLookup(
            server: NoopServerSegmentsFetcher(),
            transport: resolvedTransport,
            log: appLog
        )

        let posterStore = PosterStore(supportDirectory: supportDir, transport: resolvedTransport)
        let revealService = RevealInFileManager(log: appLog)

        // Fine-grained domain state objects
        let sourcesState = SourcesState(
            repository: sourcesRepo,
            secrets: resolvedSecrets,
            settings: resolvedSettings,
            registry: registry,
            catalogService: catalog,
            fileBridge: bridge,
            httpTransport: resolvedTransport,
            mediaServerClients: httpTransport == nil ? clients : nil,
            log: appLog
        )
        self.sources = sourcesState
        self.playbackQueue = PlaybackQueueState(windowHost: resolvedHost)
        self.library = LibraryState(
            media: mediaRepo,
            scrapeQueue: scrapeRepo,
            remoteFavorites: remoteFavRepo,
            posterStore: posterStore,
            revealService: revealService,
            httpTransport: resolvedTransport,
            videoSizeProbe: videoSizeProbe ?? FfmpegVideoSizeProbe(),
            tmdbApiKey: resolvedSettings.tmdbApiKey,
            log: appLog
        )

        // Wire reactive cross-cutting callbacks
        resolvedSettings.onLanguageChanged = { [weak resolvedHost] _ in
            resolvedHost?.syncTitles()
        }
        resolvedSettings.onProxyChanged = { [weak sourcesState] effective in
            proxyBox.set(effective)
            sourcesState?.syncProxySnapshot()
        }
        resolvedSettings.onPlaybackCachePolicyChanged = { [weak self] mode, _ in
            guard let self else { return }
            Task { @MainActor in
                if mode == .off {
                    await self.playbackCache.stop()
                } else {
                    _ = await self.playbackCache.configure(supportDir: self.supportDirectory)
                }
            }
        }
        resolvedSettings.onTmdbApiKeyChanged = { [weak self] key in
            self?.library.rebuildScraperPipeline(tmdbApiKey: key.isEmpty ? nil : key)
        }
    }

    // MARK: - Lifecycle

    /// Idempotent startup sequence:
    /// 1. Load preferences, migrate legacy prefs domain when using default backend, apply language;
    /// 2. Emit contract startup log lines (`osVersion=...`, proxy status);
    /// 3. Initialize image cache, device identity, telemetry, updates, sources, local library;
    /// 4. Start `FileBridgeServer` and `PlaybackCache` (unless `cacheMode == .off`);
    /// 5. Drain any queued cold-launch openFiles.
    public func bootstrap() async {
        guard !isBootstrapped else { return }

        if let userDefaultsBackend = settingsStore.backend as? UserDefaultsPrefsBackend {
            userDefaultsBackend.migrateLegacyPrefsIfNeeded()
        }
        await settingsStore.load()
        settings.hydrateFromStore()
        settings.refreshSystemProxy()

        if !settings.tmdbApiKey.isEmpty {
            library.rebuildScraperPipeline(tmdbApiKey: settings.tmdbApiKey)
        }

        // Contract log lines
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let locale = Locale.current.identifier
        #if DEBUG
        let mode = "debug"
        #else
        let mode = "release"
        #endif
        log.info(
            "lexinema.app",
            "Session started os=macos osVersion=\(osVersion) abi=\(Self.abiName()) locale=\(locale) mode=\(mode)"
        )
        log.info("lexinema.net", settings.systemProxy.describe())

        // Parallelize independent cold-start subsystems.
        let imageCacheService = imageCache
        let identityStore = deviceIdentity
        let telemetryService = telemetry
        let updateService = updates
        let bridge = fileBridge
        let cache = playbackCache
        let supportDir = supportDirectory
        let shouldConfigureCache = settings.cacheMode != .off

        async let secretsTask: Void = settings.loadSecrets()
        async let sourcesTask: Void = sources.load()
        async let libraryTask: Void = library.refreshLocalLibraryAndWait()
        async let imageCacheTask: String? = Task.detached(priority: .userInitiated) {
            do {
                try imageCacheService.open()
                return nil
            } catch {
                return "\(error)"
            }
        }.value
        async let identityTask: String = identityStore.ensure()
        async let telemetryTask: Void = telemetryService.initialize()
        async let updatesTask: Void = updateService.initialize()
        async let bridgeTask: String? = {
            do {
                try await bridge.start()
                return nil
            } catch {
                return "\(error)"
            }
        }()
        async let playbackCacheTask: Void = {
            if shouldConfigureCache {
                _ = await cache.configure(supportDir: supportDir)
            }
        }()

        let (_, _, _, imageCacheError, _, _, _, bridgeError, _) = await (
            secretsTask,
            sourcesTask,
            libraryTask,
            imageCacheTask,
            identityTask,
            telemetryTask,
            updatesTask,
            bridgeTask,
            playbackCacheTask
        )

        if let imageCacheError {
            lastBootstrapError = imageCacheError
            log.warn("lexinema.media", "Image cache open failed: \(imageCacheError)")
        }
        if let bridgeError {
            log.warn("lexinema.media", "FileBridge start failed: \(bridgeError)")
        }

        isBootstrapped = true

        if !pendingOpenFiles.isEmpty {
            let queued = pendingOpenFiles
            pendingOpenFiles.removeAll()
            handleOpenFiles(queued)
        }
    }

    /// Graceful termination handshake strictly capped at **800ms**.
    ///
    /// Runs `playbackQueue.activePlaybackFlusher`, `fileBridge.stop()`,
    /// `playbackCache.stop()`, `settingsStore.sync()`, and `log.flush()` concurrently.
    public func prepareQuit() async {
        log.info("lexinema.app", "Session ended trigger=window-close")

        let flusher = playbackQueue.activePlaybackFlusher
        let bridge = fileBridge
        let cache = playbackCache
        let settingsModel = settings
        let appLog = log

        var workTasks: [Task<Void, Never>] = []
        if let flusher {
            workTasks.append(Task { @MainActor in
                await flusher()
            })
        }
        workTasks.append(Task { @MainActor in
            await settingsModel.sync()
        })
        workTasks.append(Task {
            await bridge.stop()
        })
        workTasks.append(Task {
            await cache.stop()
        })
        workTasks.append(Task {
            appLog.flush()
        })

        let tasksSnapshot = workTasks
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for task in tasksSnapshot {
                    await task.value
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: Self.quitTimeoutNanoseconds)
            }
            _ = await group.next()
            group.cancelAll()
            for task in tasksSnapshot {
                task.cancel()
            }
        }
    }

    // MARK: - External events & Open files

    /// Handle double-click / Dock drop / `open -a` file paths.
    /// Buffers paths before `bootstrap()` completes and plays immediately once ready.
    public func handleOpenFiles(_ paths: [String]) {
        let cleaned = paths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }

        if !isBootstrapped {
            pendingOpenFiles.append(contentsOf: cleaned)
            return
        }

        lastUiEvent = .openFiles(cleaned)
        playbackQueue.playLocalFiles(cleaned, openWindow: true)
    }

    public func emitUiEvent(_ event: AppUiEvent) {
        lastUiEvent = event
        switch event {
        case .openSettings:
            Task { @MainActor [windowHost] in
                await windowHost.openSettings()
            }
        case .checkUpdates:
            Task { @MainActor [windowHost] in
                await windowHost.openUpdateWindow()
            }
        case .openFiles(let paths):
            handleOpenFiles(paths)
        case .quickSearch, .navigateSidebar:
            break
        }
    }

    // MARK: - Storage & maintenance actions

    public func storageUsageSummary() async -> StorageUsageSummary {
        let imageBytes = imageCache.totalBytes
        let playbackBytes = await playbackCache.totalBytes()
        let translationBytes = learningCache.translationBytes()
        let dictCount = learningCache.dictionaryCount()
        return StorageUsageSummary(
            imageCacheBytes: imageBytes,
            playbackCacheBytes: playbackBytes,
            translationCacheBytes: translationBytes,
            dictionaryCount: dictCount
        )
    }

    public func clearImageCache() throws {
        try imageCache.clear()
    }

    public func clearPlaybackCache() async {
        await playbackCache.clear()
    }

    public func clearLearningCache() async {
        _ = learningCache.evictTranslations(maxBytes: 0)
        await dictionary.clearMemory()
    }

    @discardableResult
    public func openLogsDirectory() -> Bool {
        log.openLogFolder()
    }

    // MARK: - Support directory helpers

    public static func defaultSupportDirectory() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(bundleSupportFolderName)
    }

    /// Idempotently moves the pre-rename `app.vidzer.vidzerClone` support directory
    /// into `app.lexinema.lexinema` when the new location does not yet exist.
    static func migrateLegacySupportDirectoryIfNeeded(to target: URL) {
        let fm = FileManager.default
        let parent = target.deletingLastPathComponent()
        let legacy = parent.appendingPathComponent(legacySupportFolderName)
        guard fm.fileExists(atPath: legacy.path),
              !fm.fileExists(atPath: target.appendingPathComponent("lexinema.sqlite").path) else {
            return
        }
        if !fm.fileExists(atPath: target.path) {
            try? fm.moveItem(at: legacy, to: target)
        }
    }

    private static func abiName() -> String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }
}

/// Default empty fetcher used until a media server source is active.
private struct NoopServerSegmentsFetcher: ServerSegmentsFetcher {
    func fetch(sourceId: String, itemId: String) async throws -> [MediaSegment] { [] }
    func identity(sourceId: String, itemId: String) async throws -> MediaSegmentLookupIdentity? { nil }
}

private final class ProxySnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ProxySettings

    init(_ value: ProxySettings) {
        self.value = value
    }

    func get() -> ProxySettings {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: ProxySettings) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }
}
