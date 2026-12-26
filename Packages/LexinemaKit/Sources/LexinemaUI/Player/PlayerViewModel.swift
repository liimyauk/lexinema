import AppKit
import CoreGraphics
import Foundation
import ImageIO
import LexinemaCore
import LexinemaDanmaku
import LexinemaDatabase
import LexinemaLearning
import LexinemaPlayback
import LexinemaSources
import LexinemaState
import Observation

// MARK: - Supporting UI State Types

public enum PlayerDrawerKind: String, Sendable, Equatable, CaseIterable {
    case playlist
    case chapters
    case subtitles
}

public enum PlayerPopoverKind: String, Sendable, Equatable {
    case settings
    case speed
    case tracks
    case subtitleStyle
    case danmaku
    case drawers
}

public struct PlayerOSDMessage: Sendable, Equatable {
    public let id: UUID
    public let systemImage: String
    public let text: String

    public init(id: UUID = UUID(), systemImage: String, text: String) {
        self.id = id
        self.systemImage = systemImage
        self.text = text
    }
}

public struct HoverWordState: Sendable, Equatable {
    public let rawWord: String
    public let normalizedWord: String
    public let contextSentence: String
    public var entry: DictionaryEntry?
    public var isLoading: Bool
    public var errorMessage: String?

    public init(
        rawWord: String,
        normalizedWord: String,
        contextSentence: String,
        entry: DictionaryEntry? = nil,
        isLoading: Bool = true,
        errorMessage: String? = nil
    ) {
        self.rawWord = rawWord
        self.normalizedWord = normalizedWord
        self.contextSentence = contextSentence
        self.entry = entry
        self.isLoading = isLoading
        self.errorMessage = errorMessage
    }
}

public struct SubtitleWordPiece: Sendable, Equatable, Identifiable {
    public let id: Int
    public let text: String
    public let normalizedWord: String?
    /// Precomputed lowercased normalized key for O(1) hover highlight comparisons.
    public let lookupKey: String

    public init(id: Int, text: String, normalizedWord: String?) {
        self.id = id
        self.text = text
        self.normalizedWord = normalizedWord
        self.lookupKey = normalizedWord?.lowercased() ?? ""
    }

    public var isInteractiveWord: Bool {
        normalizedWord != nil
    }
}

/// Splits a subtitle line into clickable/hoverable word pieces and separator runs.
public enum SubtitleWordTokenizer {
    public static func tokenize(_ line: String) -> [SubtitleWordPiece] {
        guard !line.isEmpty else { return [] }
        var pieces: [SubtitleWordPiece] = []
        var buffer = ""
        var currentIsWord: Bool? = nil
        var nextId = 0

        func flush() {
            guard !buffer.isEmpty else { return }
            let isWord = currentIsWord ?? false
            let normalized: String? = {
                guard isWord else { return nil }
                let norm = WordToken.normalize(buffer)
                return norm.isEmpty ? nil : norm
            }()
            pieces.append(SubtitleWordPiece(id: nextId, text: buffer, normalizedWord: normalized))
            nextId += 1
            buffer.removeAll(keepingCapacity: true)
        }

        for ch in line {
            let isWordChar = ch.isASCII && (ch.isLetter || ch == "'" || ch == "\u{2019}" || ch == "-")
            if currentIsWord == nil {
                currentIsWord = isWordChar
                buffer.append(ch)
            } else if currentIsWord == isWordChar {
                buffer.append(ch)
            } else {
                flush()
                currentIsWord = isWordChar
                buffer.append(ch)
            }
        }
        flush()
        return pieces
    }
}

// MARK: - PlayerViewModel

@Observable
@MainActor
public final class PlayerViewModel {
    public static let speedPresets: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]
    public static let defaultHoverDebounceNs: UInt64 = 350_000_000
    public static let defaultHoverDismissNs: UInt64 = 200_000_000
    public static let defaultControlsHideNs: UInt64 = 3_000_000_000

    // MARK: - Core collaborators

    @ObservationIgnored public let appState: AppState
    public let timeline = PlayerTimelineState()
    public let danmakuController = DanmakuOverlayController()
    @ObservationIgnored public var segmentSkip = PlayerSegmentSkipStateMachine()
    @ObservationIgnored public let nowPlaying: NowPlayingService
    @ObservationIgnored public let keyboardMonitor = PlayerKeyboardMonitor()
    @ObservationIgnored public let playbackPreview = PlaybackPreview()

    @ObservationIgnored private let engineFactory: (@MainActor (MpvConfiguration) throws -> MPVPlayerEngine)?
    @ObservationIgnored private let autoCreateEngine: Bool
    @ObservationIgnored private let hoverDebounceNs: UInt64
    @ObservationIgnored private let hoverDismissNs: UInt64
    @ObservationIgnored private let controlsHideNs: UInt64
    @ObservationIgnored private let nowProvider: @Sendable () -> TimeInterval
    @ObservationIgnored private let pauseCallbackOverride: (@MainActor () -> Void)?
    @ObservationIgnored private let playCallbackOverride: (@MainActor () -> Void)?

    /// Hook installed by `MPVVideoView` / `PlayerWindowView` so teardown strictly
    /// frees `MPVVideoLayer`'s OpenGL render context before `engine.shutdown()`.
    @ObservationIgnored public var detachVideoLayer: (@MainActor () -> Void)?

    /// Optional hook invoked after final progress flush (useful for tests/diagnostics).
    @ObservationIgnored public var onTeardownFlush: (@MainActor (Double) async -> Void)?

    public private(set) var engine: MPVPlayerEngine?

    // MARK: - Observable playback state (low frequency)

    public var isPlaying: Bool = false {
        didSet {
            if oldValue != isPlaying { syncActivePlaybackFlag() }
        }
    }
    public var isPaused: Bool = true {
        didSet {
            if oldValue != isPaused { syncActivePlaybackFlag() }
        }
    }
    public var isBuffering: Bool = false {
        didSet {
            if oldValue != isBuffering {
                syncBufferingSpeedTask()
            }
        }
    }
    public var isEOF: Bool = false
    public var errorMessage: String?

    public var speed: Double = 1.0
    public var baseVolume: Double = 100.0
    public var volumeBoostPercent: Int = 0
    public var isMuted: Bool = false
    public var videoFit: VideoFit = .contain
    public var shuffleEnabled: Bool = false

    public var audioTracks: [MPVTrack] = []
    public var subtitleTracks: [MPVTrack] = []
    public var selectedAudioTrackId: Int?
    public var selectedSubtitleTrackId: Int?
    public var subtitleDelaySec: Double = 0
    public var rawAssOverride: Bool = false
    public var externalSubtitles: [ExternalSubtitle] = []

    public var chapters: [MpvChapter] = []
    public var videoParams: MPVVideoParams = MPVVideoParams()
    public var audioParams: MPVAudioParams = MPVAudioParams()
    public var detailsSnapshot: PlaybackDetailsSnapshot = PlaybackDetailsSnapshot()
    public var throughCache: Bool = false
    public private(set) var isRemoteStream: Bool = false
    public private(set) var isHDRContent: Bool = false
    public private(set) var isWindowVisible: Bool = true

    // MARK: - Learning subtitles & dictionary state

    public var cues: [SubtitleCue] = [] {
        didSet { syncCurrentCuePieces() }
    }
    public var currentCueIndex: Int = -1 {
        didSet {
            if oldValue != currentCueIndex { syncCurrentCuePieces() }
        }
    }
    public private(set) var currentCuePieces: [SubtitleWordPiece] = []
    public var translations: [Int: String] = [:]
    public var loopingCueIndex: Int?
    public var isLoadingSubtitles: Bool = false
    public var subtitleStatusMessage: String?

    public var hoverWord: HoverWordState? {
        didSet {
            let nextKey = hoverWord?.normalizedWord.lowercased()
            if activeHoverLookupKey != nextKey {
                activeHoverLookupKey = nextKey
            }
        }
    }
    /// Discrete active hovered word key so dictionary network responses do not re-render subtitle word flow.
    public private(set) var activeHoverLookupKey: String?
    public var pausedByWordHover: Bool = false
    public var selectedDictionaryEntry: DictionaryEntry?
    public var selectedDictionaryWord: String?
    public var selectedDictionaryContext: String?
    public var dictionarySheetPresented: Bool = false

    public var openSubtitlesHits: [OsSubtitleHit] = []
    public var isSearchingSubtitles: Bool = false

    // MARK: - Segments & Danmaku

    public var segmentResult: SegmentQueryResult = .empty
    public var activeSegmentAction: SegmentSkipAction = .none

    public var danmakuSelection: DanmakuSelection?
    public var danmakuComments: [DanmakuComment] = []
    public var danmakuOffsetMs: Int = 0
    public var danmakuSearchMatches: [DanmakuMatch] = []
    public var isSearchingDanmaku: Bool = false
    public var danmakuStatusMessage: String?

    // MARK: - Chrome / Overlays / Preview

    public var topBarVisible: Bool = true {
        didSet {
            if !oldValue && topBarVisible && !throughCache {
                updateNetworkSpeedSample(force: true)
            }
        }
    }
    public var bottomBarVisible: Bool = true
    @ObservationIgnored public private(set) var pointerInTopZone: Bool = false
    @ObservationIgnored public private(set) var pointerInBottomZone: Bool = false
    public var activeDrawer: PlayerDrawerKind?
    public var activePopover: PlayerPopoverKind?
    public var showDetailsPanel: Bool = false {
        didSet {
            guard oldValue != showDetailsPanel else { return }
            engine?.setDiagnosticsObservationEnabled(showDetailsPanel)
            if showDetailsPanel {
                if !throughCache {
                    updateNetworkSpeedSample(force: true)
                }
                if let snap = engine?.snapshot {
                    refreshDetailsSnapshot(from: snap)
                } else if detailsSnapshot.cacheSpeedBytesPerSec != timeline.networkSpeedBytesPerSec {
                    detailsSnapshot.cacheSpeedBytesPerSec = timeline.networkSpeedBytesPerSec
                }
            }
            syncBufferingSpeedTask()
        }
    }
    public var osdMessage: PlayerOSDMessage?

    public var isFullscreen: Bool = false
    public var isPiP: Bool = false
    public var isPinned: Bool = false

    public var seekPreviewImage: CGImage?
    @ObservationIgnored public var seekPreviewPositionSec: Double?

    // MARK: - Internal runtime bookkeeping

    @ObservationIgnored private var started = false
    @ObservationIgnored private var isTornDown = false
    @ObservationIgnored private var flusherToken: Bool = false
    @ObservationIgnored private var observedPlayToken: Int = -1
    @ObservationIgnored private var activeItemKey: String?
    @ObservationIgnored private var activeStreamTarget: StreamTarget?
    @ObservationIgnored private var activeTargetThroughCache: Bool = false
    @ObservationIgnored private var activeResolvedUrl: String?
    @ObservationIgnored private var activeCustomUserAgent: String?
    @ObservationIgnored private var activeExternalSubtitles: [JellyfinExternalSubtitleStream] = []
    @ObservationIgnored private var activePlaySessionId: String?
    @ObservationIgnored private var activeMediaSourceId: String?
    @ObservationIgnored private var lastPersistedTechSpecsByKey: [String: MediaTechSpecs] = [:]
    @ObservationIgnored private let techSpecsCache: MediaTechSpecsCache
    @ObservationIgnored private var isRemoteDirectPreview: Bool = false
    @ObservationIgnored private var streamRecoveryAttempts: Int = 0
    @ObservationIgnored private var lastRecoveryPositionSec: Double = 0
    @ObservationIgnored private var autoFittedItemKey: String?
    @ObservationIgnored private var autoFullscreenApplied: Bool = false
    @ObservationIgnored private var restoredTracksForItemKey: String?
    @ObservationIgnored private var audioDiagnosticsLoggedKey: String?
    @ObservationIgnored private var audioUnavailableWarningLoggedKey: String?
    @ObservationIgnored private var lastTracks: [MPVTrack] = []
    @ObservationIgnored private var preMuteVolume: Double = 100.0
    @ObservationIgnored private var activeReporter: PlaybackReporter?
    @ObservationIgnored private var networkSpeed = NetworkSpeed(windowSize: 5)
    @ObservationIgnored private var lastSpeedSampleTime: TimeInterval = 0
    @ObservationIgnored private var lastSpeedSampleBytes: Int64 = 0
    @ObservationIgnored private var hasSpeedSampleBaseline: Bool = false
    /// Internal hooks for deterministic network-speed regression tests.
    @ObservationIgnored var cachedFetchedBytesProvider: (() -> Int64)?
    @ObservationIgnored var bufferingSpeedSampleIntervalNs: UInt64 = 1_000_000_000
    @ObservationIgnored var isBufferingSpeedSamplingActive: Bool { bufferingSpeedTask != nil }
    @ObservationIgnored private var isHoveringWord = false
    @ObservationIgnored private var isHoveringCard = false
    @ObservationIgnored private var lastDanmakuSettings: DanmakuSettings?
    @ObservationIgnored private var danmakuBuildVersion: Int = 0

    @ObservationIgnored private var streamTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var streamOpenTask: Task<Void, Never>?
    @ObservationIgnored private var streamRecoveryTask: Task<Void, Never>?
    @ObservationIgnored private var mediaLoadTask: Task<Void, Never>?
    @ObservationIgnored private var danmakuRebuildTask: Task<Void, Never>?
    @ObservationIgnored private var hoverDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var hoverDismissTask: Task<Void, Never>?
    @ObservationIgnored private var topHideTask: Task<Void, Never>?
    @ObservationIgnored private var bottomHideTask: Task<Void, Never>?
    @ObservationIgnored private var topHideDeadlineUptime: TimeInterval = 0
    @ObservationIgnored private var bottomHideDeadlineUptime: TimeInterval = 0
    @ObservationIgnored private var lastPointerActivityUptime: TimeInterval = 0
    @ObservationIgnored private var osdHideTask: Task<Void, Never>?
    @ObservationIgnored private var bufferingSpeedTask: Task<Void, Never>?
    @ObservationIgnored private var progressTimerTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var lastPreviewRequestTime: TimeInterval = 0
    @ObservationIgnored private var lastNowPlayingPushTime: TimeInterval = 0
    @ObservationIgnored private var lastNowPlayingTitle: String = ""
    @ObservationIgnored private var lastNowPlayingPlaying: Bool = false
    @ObservationIgnored private var lastNowPlayingRate: Double = 0
    @ObservationIgnored private var lastNowPlayingDuration: Double = 0

    @ObservationIgnored private let positionSaveQueue = DispatchQueue(label: "lexinema.player.position-save", qos: .utility)
    @ObservationIgnored private let positionSaveGroup = DispatchGroup()

    // MARK: - Init

    public init(
        appState: AppState,
        autoCreateEngine: Bool = true,
        engineFactory: (@MainActor (MpvConfiguration) throws -> MPVPlayerEngine)? = nil,
        nowPlaying: NowPlayingService = NowPlayingService(),
        hoverDebounceNs: UInt64 = PlayerViewModel.defaultHoverDebounceNs,
        hoverDismissNs: UInt64 = PlayerViewModel.defaultHoverDismissNs,
        controlsHideNs: UInt64 = PlayerViewModel.defaultControlsHideNs,
        nowProvider: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        playCallbackOverride: (@MainActor () -> Void)? = nil,
        pauseCallbackOverride: (@MainActor () -> Void)? = nil,
        techSpecsCache: MediaTechSpecsCache = .shared
    ) {
        self.appState = appState
        self.autoCreateEngine = autoCreateEngine
        self.engineFactory = engineFactory
        self.nowPlaying = nowPlaying
        self.hoverDebounceNs = hoverDebounceNs
        self.hoverDismissNs = hoverDismissNs
        self.controlsHideNs = controlsHideNs
        self.nowProvider = nowProvider
        self.playCallbackOverride = playCallbackOverride
        self.pauseCallbackOverride = pauseCallbackOverride
        self.techSpecsCache = techSpecsCache

        self.baseVolume = appState.settings.volume
        self.preMuteVolume = appState.settings.volume > 0 ? appState.settings.volume : 100.0
        self.speed = appState.settings.rememberSpeed ? appState.settings.playbackSpeed : 1.0
        self.isPinned = appState.settings.playerAlwaysOnTop
        self.lastDanmakuSettings = appState.settings.danmakuSettings
    }

    // MARK: - Derived convenience

    public var currentItem: QueueItem? { appState.playbackQueue.currentItem }
    public var queue: [QueueItem] { appState.playbackQueue.queue }
    public var currentIndex: Int { appState.playbackQueue.currentIndex }

    public var displaySubtitleMeta: String {
        guard let item = currentItem else { return "" }
        var parts: [String] = []
        if let series = item.seriesName, !series.isEmpty {
            parts.append(series)
        }
        if let s = item.seasonNumber, let e = item.episodeNumber {
            parts.append(String(format: "S%02dE%02d", s, e))
        } else if let e = item.episodeNumber {
            parts.append("E\(String(format: "%02d", e))")
        }
        return parts.joined(separator: " · ")
    }

    public var currentCue: SubtitleCue? {
        guard cues.indices.contains(currentCueIndex) else { return nil }
        return cues[currentCueIndex]
    }

    public var effectiveVolume: Double {
        VolumeModel.effectiveVolume(base: baseVolume, boostPercent: volumeBoostPercent, muted: isMuted)
    }

    public var shouldRenderLearningOverlay: Bool {
        appState.settings.learningMode && !cues.isEmpty && !isSelectedSubtitleTrackBitmap
    }

    /// Subtitle codecs that carry bitmaps (PGS / VobSub / DVB / XSUB). libmpv renders these
    /// natively and they can never be converted to text cues for the learning overlay.
    static let bitmapSubtitleCodecs: Set<String> = [
        "hdmv_pgs_subtitle", "pgs", "dvd_subtitle", "dvdsub", "vobsub",
        "dvb_subtitle", "xsub", "dvb_teletext",
    ]

    static func isBitmapSubtitleCodec(_ codec: String?) -> Bool {
        guard let codec else { return false }
        let normalized = codec.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        if bitmapSubtitleCodecs.contains(normalized) { return true }
        return normalized.contains("pgs") || normalized.contains("dvd_sub") || normalized.contains("vobsub")
    }

    /// True when the selected libmpv subtitle track is bitmap-based, in which case libmpv must
    /// render it natively (`sub-visibility=yes`) instead of the SwiftUI learning overlay.
    private var isSelectedSubtitleTrackBitmap: Bool {
        guard let id = selectedSubtitleTrackId,
              let track = subtitleTracks.first(where: { $0.id == id && $0.kind == .subtitle }) else {
            return false
        }
        return Self.isBitmapSubtitleCodec(track.codec)
    }

    public var isLoopingCurrentSentence: Bool {
        loopingCueIndex != nil
    }

    public func setWindowVisible(_ visible: Bool) {
        if isWindowVisible != visible {
            isWindowVisible = visible
            syncBufferingSpeedTask()
        }
    }

    private func syncActivePlaybackFlag() {
        let active = !isTornDown && isPlaying && !isPaused
        if appState.playbackQueue.isActivelyPlaying != active {
            appState.playbackQueue.isActivelyPlaying = active
        }
    }

    private func syncCurrentCuePieces() {
        guard cues.indices.contains(currentCueIndex) else {
            if !currentCuePieces.isEmpty { currentCuePieces = [] }
            return
        }
        currentCuePieces = SubtitleWordTokenizer.tokenize(cues[currentCueIndex].plainText)
    }

    private nonisolated static func isHDRVideoParams(_ params: MPVVideoParams) -> Bool {
        let gamma = params.gamma.lowercased()
        let primaries = params.primaries.lowercased()
        if gamma == "pq" || gamma == "hlg" || gamma == "smpte2084" || gamma == "arib-std-b67" {
            return true
        }
        if params.sigPeak > 1.05 {
            return true
        }
        if primaries.contains("2020"), !gamma.isEmpty, gamma != "bt.1886", gamma != "srgb" {
            return true
        }
        return false
    }

    private func mpvDiskCacheDirectoryPath() -> String {
        appState.supportDirectory.appendingPathComponent("mpvDiskCache", isDirectory: true).path
    }

    /// Returns the active chapter title at `seconds`, or `nil` when before the first chapter,
    /// when there are no chapters, or when the matched chapter title is empty.
    public nonisolated static func chapterTitle(at seconds: Double, in chapters: [MpvChapter]) -> String? {
        guard seconds.isFinite, !chapters.isEmpty else { return nil }
        var match: MpvChapter?
        for ch in chapters {
            guard ch.start.isFinite, ch.start <= seconds else { continue }
            if match == nil || ch.start >= match!.start {
                match = ch
            }
        }
        guard let title = match?.title.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else {
            return nil
        }
        return title
    }

    /// Formats remaining time as `"-MM:SS"`, `"-H:MM:SS"`, or `"-00:00"` when clamped.
    public nonisolated static func formatRemainingTime(positionSec: Double, durationSec: Double) -> String {
        guard durationSec.isFinite, durationSec > 0 else { return "-00:00" }
        let safePosition = positionSec.isFinite ? max(0, positionSec) : 0
        let remaining = max(0, durationSec - safePosition)
        let total = Int(remaining.rounded(.down))
        guard total > 0 else { return "-00:00" }
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "-%d:%02d:%02d", h, m, s)
        }
        return String(format: "-%02d:%02d", m, s)
    }

    // MARK: - Lifecycle

    public func start(window: NSWindow?) {
        guard !started, !isTornDown else { return }
        started = true

        isFullscreen = appState.windowHost.playerFullscreen
        isPiP = appState.windowHost.inPictureInPicture
        isPinned = appState.windowHost.playerAlwaysOnTop || appState.settings.playerAlwaysOnTop
        if isPinned {
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.appState.windowHost.setPlayerAlwaysOnTop(true)
            }
        }

        appState.windowHost.setPlayerFullscreenListener { [weak self] fs in
            self?.isFullscreen = fs
        }

        installPlaybackFlusher()
        attachNowPlaying()
        keyboardMonitor.start(window: window) { [weak self] action in
            self?.handleKeyAction(action) ?? false
        }

        if autoCreateEngine {
            createEngineIfNeeded()
        }

        startObservationLoops()
        startProgressTimer()
        revealBothBars()

        observedPlayToken = appState.playbackQueue.playToken
        if let item = appState.playbackQueue.currentItem {
            loadItem(item)
        }
    }

    public func updateKeyboardWindow(_ window: NSWindow?) {
        guard started, !isTornDown else { return }
        keyboardMonitor.start(window: window) { [weak self] action in
            self?.handleKeyAction(action) ?? false
        }
    }

    public func installPlaybackFlusher() {
        flusherToken = true
        appState.playbackQueue.activePlaybackFlusher = { [weak self] in
            guard let self else { return }
            await self.flushProgress(isStopping: true)
        }
    }

    private func createEngineIfNeeded() {
        guard engine == nil else { return }
        let cacheDir = mpvDiskCacheDirectoryPath()
        try? FileManager.default.createDirectory(atPath: cacheDir, withIntermediateDirectories: true)
        let config = MpvConfiguration(
            bufferBytes: MpvConfiguration.defaultBufferBytes,
            cacheDirectory: cacheDir,
            volume: Int(effectiveVolume.rounded()),
            speed: speed
        )
        do {
            let created: MPVPlayerEngine
            if let engineFactory {
                created = try engineFactory(config)
            } else {
                created = try MPVPlayerEngine(configuration: config, log: appState.log)
            }
            engine = created
            created.setDiagnosticsObservationEnabled(showDetailsPanel)
            applyCachePolicyToEngine()
            syncSubtitleRenderingMode()
            subscribeToEngine(created)
        } catch {
            errorMessage = "\(error)"
            appState.log.error("lexinema.playback", "Failed to initialize MPVPlayerEngine: \(error)")
        }
    }

    /// Idempotent async teardown ensuring strict cleanup order:
    /// timers/streams -> keyboard/NowPlaying/flusher -> progress report ->
    /// `MPVVideoLayer.detach()` -> `PlaybackPreview.dispose()` -> `MPVPlayerEngine.shutdown()`.
    public func teardown() async {
        guard !isTornDown else { return }
        isTornDown = true

        if let prevTarget = activeStreamTarget, activeTargetThroughCache {
            appState.playbackCache.cancelFills(for: prevTarget)
        }
        activeStreamTarget = nil
        activeTargetThroughCache = false
        activeMediaSourceId = nil
        lastPersistedTechSpecsByKey.removeAll()
        isRemoteStream = false
        appState.playbackQueue.isActivelyPlaying = false

        cancelRuntimeActivities()
        resetNetworkSpeedSampleWindow()
        keyboardMonitor.stop()
        nowPlaying.detach()
        appState.windowHost.setPlayerFullscreenListener(nil)
        if flusherToken {
            appState.playbackQueue.activePlaybackFlusher = nil
            flusherToken = false
        }

        await appState.translationPrefetch.cancelAll()
        await flushProgress(isStopping: true)
        await drainPendingPositionWrites()
        if let onTeardownFlush {
            await onTeardownFlush(timeline.positionSec)
        }

        // Strictly detach OpenGL render context before shutting down mpv_handle.
        detachVideoLayer?()
        detachVideoLayer = nil

        await playbackPreview.dispose()

        if let activeEngine = engine {
            engine = nil
            await Task.detached(priority: .userInitiated) {
                activeEngine.shutdown()
            }.value
        }
    }

    /// Synchronous teardown used from `NSWindowDelegate.windowWillClose` so closing
    /// the window immediately silences audio and releases `MPVVideoLayer` + `mpv_handle`.
    public func teardownSync() {
        guard !isTornDown else { return }
        isTornDown = true

        let finalPosition = timeline.positionSec
        let itemToSave = currentItem
        let reporter = activeReporter
        activeReporter = nil

        if let prevTarget = activeStreamTarget, activeTargetThroughCache {
            appState.playbackCache.cancelFills(for: prevTarget)
        }
        activeStreamTarget = nil
        activeTargetThroughCache = false
        activeMediaSourceId = nil
        lastPersistedTechSpecsByKey.removeAll()
        isRemoteStream = false
        appState.playbackQueue.isActivelyPlaying = false

        cancelRuntimeActivities()
        resetNetworkSpeedSampleWindow()
        keyboardMonitor.stop()
        nowPlaying.detach()
        appState.windowHost.setPlayerFullscreenListener(nil)
        if flusherToken {
            appState.playbackQueue.activePlaybackFlusher = nil
            flusherToken = false
        }

        let prefetch = appState.translationPrefetch
        Task.detached(priority: .utility) {
            await prefetch.cancelAll()
        }

        saveLocalPosition(item: itemToSave, positionSec: finalPosition)
        if let reporter {
            Task.detached(priority: .utility) {
                await reporter.stop(position: finalPosition)
            }
        }
        if let onTeardownFlush {
            Task { @MainActor in
                await onTeardownFlush(finalPosition)
            }
        }

        // Detach render context before terminating mpv_handle.
        detachVideoLayer?()
        detachVideoLayer = nil

        let preview = playbackPreview
        Task.detached(priority: .utility) {
            await preview.dispose()
        }

        if let activeEngine = engine {
            engine = nil
            // Quick async command silences audio immediately on the main thread
            // (an mpv "stop" command returns at once, even on a stalled remote
            // stream); the heavyweight handle teardown is pushed off the main
            // thread so closing the window never blocks on a weak network.
            activeEngine.stop()
            Task.detached(priority: .userInitiated) {
                activeEngine.shutdown()
            }
        }
    }

    private func cancelRuntimeActivities() {
        streamOpenTask?.cancel()
        streamOpenTask = nil
        streamRecoveryTask?.cancel()
        streamRecoveryTask = nil
        mediaLoadTask?.cancel()
        mediaLoadTask = nil
        danmakuRebuildTask?.cancel()
        danmakuRebuildTask = nil
        hoverDebounceTask?.cancel()
        hoverDebounceTask = nil
        hoverDismissTask?.cancel()
        hoverDismissTask = nil
        topHideTask?.cancel()
        topHideTask = nil
        bottomHideTask?.cancel()
        bottomHideTask = nil
        osdHideTask?.cancel()
        osdHideTask = nil
        bufferingSpeedTask?.cancel()
        bufferingSpeedTask = nil
        progressTimerTask?.cancel()
        progressTimerTask = nil
        previewTask?.cancel()
        previewTask = nil
        for task in streamTasks {
            task.cancel()
        }
        streamTasks.removeAll()
    }

    // MARK: - Observation & Engine Streams

    private func startObservationLoops() {
        observePlayTokenChanges()
        observeDanmakuSettingsChanges()
        observeLearningModeChanges()
    }

    /// Keeps libmpv subtitle rendering in step when learning mode is toggled outside the
    /// player popover (e.g. the Settings window).
    private func observeLearningModeChanges() {
        guard !isTornDown else { return }
        withObservationTracking {
            _ = appState.settings.learningMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isTornDown else { return }
                self.syncSubtitleRenderingMode()
                self.observeLearningModeChanges()
            }
        }
    }

    private func observePlayTokenChanges() {
        guard !isTornDown else { return }
        withObservationTracking {
            _ = appState.playbackQueue.playToken
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isTornDown else { return }
                let token = self.appState.playbackQueue.playToken
                if token != self.observedPlayToken {
                    self.observedPlayToken = token
                    if let next = self.appState.playbackQueue.currentItem {
                        self.loadItem(next)
                    }
                }
                self.observePlayTokenChanges()
            }
        }
    }

    private func observeDanmakuSettingsChanges() {
        guard !isTornDown else { return }
        withObservationTracking {
            _ = appState.settings.danmakuSettings
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isTornDown else { return }
                let updated = self.appState.settings.danmakuSettings
                if let previous = self.lastDanmakuSettings {
                    if updated != previous {
                        self.lastDanmakuSettings = updated
                        let filterChanged = previous.showScroll != updated.showScroll
                            || previous.showTop != updated.showTop
                            || previous.showBottom != updated.showBottom
                            || previous.showFixed != updated.showFixed
                            || previous.showColored != updated.showColored
                            || previous.conversion != updated.conversion
                            || previous.blockRules != updated.blockRules
                        let offsetChanged = previous.offsetMs != updated.offsetMs
                        if filterChanged {
                            self.rebuildDanmakuSessionAsync(settings: updated)
                        } else if offsetChanged {
                            self.danmakuOffsetMs = updated.offsetMs
                            self.rebuildDanmakuSession()
                        } else {
                            // Appearance-only slider change (fontSize/opacity/area/speed): zero session rebuild.
                            var effective = updated
                            effective.offsetMs = self.danmakuOffsetMs
                            self.danmakuController.updateAppearance(settings: effective)
                        }
                    }
                } else {
                    self.lastDanmakuSettings = updated
                }
                self.observeDanmakuSettingsChanges()
            }
        }
    }

    private func subscribeToEngine(_ engine: MPVPlayerEngine) {
        let posTask = Task { @MainActor [weak self] in
            for await update in engine.positionStream() {
                guard let self, !self.isTornDown else { break }
                self.handlePositionUpdate(position: update.position, buffered: update.bufferedPosition)
            }
        }
        let snapTask = Task { @MainActor [weak self] in
            for await snap in engine.snapshotStream() {
                guard let self, !self.isTornDown else { break }
                self.handleSnapshot(snap)
            }
        }
        let endTask = Task { @MainActor [weak self] in
            for await event in engine.endFileStream() {
                guard let self, !self.isTornDown else { break }
                self.handleEndFile(event)
            }
        }
        streamTasks.append(contentsOf: [posTask, snapTask, endTask])
    }

    // MARK: - Media Loading

    public func loadItem(_ item: QueueItem) {
        guard !isTornDown else { return }

        // Cancel pending stream opening / recovery and any previous episode's cache fills immediately.
        streamOpenTask?.cancel()
        streamOpenTask = nil
        streamRecoveryTask?.cancel()
        streamRecoveryTask = nil
        mediaLoadTask?.cancel()
        mediaLoadTask = nil
        danmakuRebuildTask?.cancel()
        danmakuRebuildTask = nil
        bufferingSpeedTask?.cancel()
        bufferingSpeedTask = nil
        streamRecoveryAttempts = 0
        lastRecoveryPositionSec = 0

        if let prevTarget = activeStreamTarget, activeTargetThroughCache {
            appState.playbackCache.cancelFills(for: prevTarget)
        }

        // Flush previous item progress before switching.
        let prevItem = activeItemKey != nil && activeItemKey != item.key ? currentItem : nil
        if let prevReporter = activeReporter {
            let pos = timeline.positionSec
            activeReporter = nil
            Task.detached(priority: .utility) {
                await prevReporter.stop(position: pos)
            }
        }
        if let prevItem {
            saveLocalPosition(item: prevItem, positionSec: timeline.positionSec)
        }

        activeItemKey = item.key
        activeStreamTarget = nil
        throughCache = false
        activeTargetThroughCache = false
        activeResolvedUrl = nil
        activeCustomUserAgent = nil
        activeExternalSubtitles = []
        activePlaySessionId = nil
        activeMediaSourceId = nil
        lastPersistedTechSpecsByKey.removeAll()
        isRemoteDirectPreview = false
        autoFittedItemKey = nil
        restoredTracksForItemKey = nil
        audioDiagnosticsLoggedKey = nil
        audioUnavailableWarningLoggedKey = nil
        lastTracks = []
        selectedAudioTrackId = nil
        selectedSubtitleTrackId = nil
        audioTracks = []
        subtitleTracks = []

        timeline.reset()
        segmentSkip.reset()
        activeSegmentAction = .none
        segmentResult = .empty
        cues = []
        currentCueIndex = -1
        translations = [:]
        loopingCueIndex = nil
        externalSubtitles = []
        subtitleDelaySec = 0
        hoverWord = nil
        pausedByWordHover = false
        openSubtitlesHits = []
        subtitleStatusMessage = nil
        danmakuComments = []
        danmakuSelection = nil
        danmakuOffsetMs = 0
        danmakuSearchMatches = []
        danmakuStatusMessage = nil
        danmakuController.reset()
        seekPreviewImage = nil
        seekPreviewPositionSec = nil
        isHDRContent = false
        resetNetworkSpeedSampleWindow()
        errorMessage = nil
        isEOF = false
        // Previous item's subtitle selection is gone; hide mpv subtitles until the new
        // file reports its tracks (otherwise the last item's track keeps rendering).
        syncSubtitleRenderingMode()

        let prefetch = appState.translationPrefetch
        Task.detached(priority: .utility) {
            await prefetch.reset()
        }

        let sourceTypeLower = item.sourceType?.lowercased()
        let isEmbyOrJellyfin = (sourceTypeLower == "emby" || sourceTypeLower == "jellyfin")
        let isRemoteLikeSource = isEmbyOrJellyfin || sourceTypeLower == "plex"
        isRemoteStream = item.target.url != nil || (item.target.localPath == nil && isRemoteLikeSource)

        detailsSnapshot = PlaybackDetailsSnapshot(
            protocolName: PlaybackDetailsSnapshot.protocolOf(item),
            fileExtension: PlaybackDetailsSnapshot.extensionOf(item.target),
            throughCache: false,
            isRemote: isRemoteStream,
            fileSizeBytes: PlaybackDetailsSnapshot.localFileSize(item.target)
        )

        if isEmbyOrJellyfin,
           let sourceId = item.sourceId,
           let remoteId = item.remoteItemId,
           appState.sources.sources.contains(where: { $0.id == sourceId }) {
            let requestedMediaSourceId = Self.extractMediaSourceId(from: item.target.url)
            // Lazy on-demand PlaybackInfo resolution so stale 302 links / playSessionIds are refreshed.
            streamOpenTask = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled, !self.isTornDown, self.activeItemKey == item.key else { return }
                let source = await self.resolveJellyfinEmbySource(sourceId: sourceId)
                guard !Task.isCancelled, !self.isTornDown, self.activeItemKey == item.key else { return }
                let resolvedPlayback = await source?.resolvePlaybackTarget(
                    itemId: remoteId,
                    mediaSourceId: requestedMediaSourceId
                )
                guard !Task.isCancelled, !self.isTornDown, self.activeItemKey == item.key else { return }

                let effectiveTarget = resolvedPlayback?.target ?? item.target
                let customUA = source?.customUserAgent
                self.activeCustomUserAgent = customUA
                self.activeExternalSubtitles = resolvedPlayback?.externalSubtitles ?? []
                self.activePlaySessionId = resolvedPlayback?.playSessionId
                self.activeMediaSourceId = resolvedPlayback?.mediaSourceId ?? requestedMediaSourceId

                self.openResolvedTarget(
                    item: item,
                    target: effectiveTarget,
                    startSeconds: item.startPosition,
                    userAgent: customUA
                )

                if let source {
                    let sessionId = resolvedPlayback?.playSessionId ?? PlaybackReporter.makePlaySessionId()
                    let reporter = PlaybackReporter(gateway: source, itemId: remoteId, playSessionId: sessionId)
                    self.activeReporter = reporter
                    let resume = item.startPosition
                    Task.detached(priority: .utility) {
                        await reporter.start(resumeAt: resume)
                    }
                } else {
                    self.activeReporter = nil
                }

                self.pushNowPlaying(force: true)
                self.startConcurrentMediaLoads(
                    for: item,
                    serverSubtitles: self.activeExternalSubtitles,
                    resolvedSource: source
                )
            }
            return
        }

        openResolvedTarget(item: item, target: item.target, startSeconds: item.startPosition, userAgent: nil)

        // Start remote reporter when applicable (non-configured source fallback / mock tests).
        if let sourceId = item.sourceId,
           let remoteId = item.remoteItemId {
            let resume = item.startPosition
            Task { @MainActor [weak self] in
                guard let self,
                      let server = await self.resolveJellyfinEmbySource(sourceId: sourceId),
                      self.activeItemKey == item.key else { return }
                let reporter = PlaybackReporter(gateway: server, itemId: remoteId)
                self.activeReporter = reporter
                await reporter.start(resumeAt: resume)
            }
        } else {
            activeReporter = nil
        }

        pushNowPlaying(force: true)
        startConcurrentMediaLoads(for: item, serverSubtitles: [], resolvedSource: nil)
    }

    private nonisolated static func extractMediaSourceId(from urlString: String?) -> String? {
        guard let urlString, !urlString.isEmpty,
              let components = URLComponents(string: urlString),
              let items = components.queryItems else {
            return nil
        }
        guard let value = items.first(where: {
            $0.name.caseInsensitiveCompare("mediasourceid") == .orderedSame
        })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    private func resolveJellyfinEmbySource(sourceId: String) async -> JellyfinEmbySource? {
        if let existing = await appState.mediaServers.source(for: sourceId) as? JellyfinEmbySource {
            return existing
        }
        if let live = appState.sources.liveSource(for: sourceId) as? JellyfinEmbySource {
            return live
        }
        if let config = appState.sources.sources.first(where: { $0.id == sourceId }) {
            return await appState.sources.ensureLiveSource(for: config) as? JellyfinEmbySource
        }
        return nil
    }

    func openResolvedTarget(
        item: QueueItem,
        target: StreamTarget,
        startSeconds: TimeInterval?,
        userAgent: String?
    ) {
        let policy = MpvCachePolicy(mode: appState.settings.cacheMode, learningMode: appState.settings.learningMode)
        appState.playbackCache.policy = policy

        let startOffset: Int64 = {
            guard let known = target.knownLength, known > 0,
                  let start = startSeconds, start > 0,
                  timeline.durationSec > 0 else { return 0 }
            let fraction = min(max(start / timeline.durationSec, 0), 0.99)
            return Int64(Double(known) * fraction)
        }()

        let resolvedTarget: (url: String, throughCache: Bool) = {
            if target.url != nil, appState.settings.cacheMode != .off {
                return appState.playbackCache.openMpv(target, startOffset: startOffset)
            }
            return (url: target.url ?? target.localPath ?? "", throughCache: false)
        }()
        throughCache = resolvedTarget.throughCache
        let sourceTypeLower = item.sourceType?.lowercased()
        let isRemoteLikeSource = (sourceTypeLower == "emby" || sourceTypeLower == "jellyfin" || sourceTypeLower == "plex")
        isRemoteStream = target.url != nil || (target.localPath == nil && isRemoteLikeSource)
        activeStreamTarget = target
        activeTargetThroughCache = resolvedTarget.throughCache
        activeResolvedUrl = resolvedTarget.url
        if detailsSnapshot.throughCache != throughCache {
            detailsSnapshot.throughCache = throughCache
        }
        if detailsSnapshot.isRemote != isRemoteStream {
            detailsSnapshot.isRemote = isRemoteStream
        }
        let resolvedExtension = PlaybackDetailsSnapshot.extensionOf(target)
        if !resolvedExtension.isEmpty && detailsSnapshot.fileExtension != resolvedExtension {
            detailsSnapshot.fileExtension = resolvedExtension
        }
        if throughCache {
            anchorCacheSpeedBaseline()
        }
        syncBufferingSpeedTask()

        if !resolvedTarget.url.isEmpty {
            applyCachePolicyToEngine()
            engine?.setVolume(effectiveVolume)
            engine?.setSpeed(speed)
            engine?.open(
                url: resolvedTarget.url,
                headers: throughCache ? [:] : target.headers,
                startSeconds: startSeconds,
                autoPlay: true,
                userAgent: userAgent
            )
            isPlaying = true
            isPaused = false
        }
    }

    private func startConcurrentMediaLoads(
        for item: QueueItem,
        serverSubtitles: [JellyfinExternalSubtitleStream],
        resolvedSource: JellyfinEmbySource?
    ) {
        let resolvedUrl = activeResolvedUrl
        let usingCache = throughCache
        let previewHeaders = usingCache ? [:] : (activeStreamTarget?.headers ?? item.target.headers)

        mediaLoadTask?.cancel()
        mediaLoadTask = Task { @MainActor [weak self] in
            guard let self, !self.isTornDown, self.activeItemKey == item.key else { return }
            async let preview: Void = self.setupPreviewSource(
                for: item,
                resolvedUrl: resolvedUrl,
                throughCache: usingCache,
                headers: previewHeaders
            )
            async let subtitles: Void = self.loadSubtitlesForCurrentItem(
                item,
                serverSubtitles: serverSubtitles,
                resolvedSource: resolvedSource
            )
            async let segments: Void = self.loadSegmentsForCurrentItem(item, resolvedSource: resolvedSource)
            async let danmaku: Void = self.loadDanmakuForCurrentItem(item)
            _ = await (preview, subtitles, segments, danmaku)
        }
    }

    private func applyCachePolicyToEngine() {
        let policy = MpvCachePolicy(mode: appState.settings.cacheMode, learningMode: appState.settings.learningMode)
        appState.playbackCache.policy = policy
        guard let engine else { return }
        if throughCache {
            // Let BlockStore own persistent disk caching to eliminate 2x SSD write amplification.
            _ = engine.setProperty("cache-on-disk", "no")
            _ = engine.setProperty("demuxer-max-bytes", String(48 * 1024 * 1024))
            _ = engine.setProperty("demuxer-max-back-bytes", String(24 * 1024 * 1024))
            _ = engine.setProperty("cache-secs", "60")
        } else {
            let isRemote = isRemoteStream
            let shouldCache = policy.shouldCache(isRemote: isRemote)
            let dir = mpvDiskCacheDirectoryPath()
            if shouldCache {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            }
            _ = engine.setProperty("cache-dir", dir)
            _ = engine.setProperty("cache-on-disk", shouldCache ? "yes" : "no")
            _ = engine.setProperty("demuxer-max-bytes", String(MpvConfiguration.defaultBufferBytes))
            _ = engine.setProperty("demuxer-max-back-bytes", String(MpvConfiguration.defaultBufferBytes))
        }
    }

    // MARK: - High-frequency tick & Snapshot handling

    private func handlePositionUpdate(position: TimeInterval, buffered: TimeInterval) {
        if timeline.positionSec != position {
            timeline.positionSec = position
        }
        let nextBuffered = max(buffered, position)
        if timeline.bufferedSec != nextBuffered {
            timeline.bufferedSec = nextBuffered
        }

        if streamRecoveryAttempts > 0 && position > lastRecoveryPositionSec + 2.0 {
            streamRecoveryAttempts = 0
        }

        let posMs = Int((max(0, position) * 1000.0).rounded())

        // Danmaku incremental advancement + monotonic interpolation clock sync.
        if appState.settings.danmakuEnabled {
            danmakuController.syncClock(
                positionMs: posMs,
                speed: speed,
                isFrozen: isPaused || isBuffering,
                uptime: nowProvider()
            )
            danmakuController.advance(to: posMs)
        }

        // O(1) network speed estimation (keeps cache-proxy baseline warm; mpv query stays gated).
        updateNetworkSpeedSample()

        // Single-sentence repeat loop.
        if let loopIdx = loopingCueIndex, cues.indices.contains(loopIdx) {
            let cue = cues[loopIdx]
            if position >= cue.end - 0.04 {
                seek(to: cue.start, exact: true)
                return
            }
        }

        // Update active learning subtitle cue only when index changes.
        if !cues.isEmpty {
            let idx = SentenceNavigation.sentenceIndex(at: position, in: cues)
            if idx != currentCueIndex {
                currentCueIndex = idx
                translateCurrentAndPrefetch(startingAt: idx)
            }
        }

        // Segment skip state machine evaluation.
        if !segmentResult.segments.isEmpty {
            let action = segmentSkip.evaluate(
                positionMs: posMs,
                result: segmentResult,
                introMode: appState.settings.introSkipMode,
                outroMode: appState.settings.outroSkipMode,
                now: nowProvider()
            )
            if case .skipNow(let seg) = action {
                activeSegmentAction = .none
                segmentSkip.markSkipped(seg)
                seek(to: Double(seg.endMs) / 1000.0)
                showOSD(systemImage: "forward.fill", text: seg.isIntro ? "Skipped Intro" : "Skipped Outro")
            } else if action != activeSegmentAction {
                activeSegmentAction = action
            }
        }

        pushNowPlaying(force: false)
    }

    /// Applies one engine snapshot to view-model state. Internal (not private) so regression
    /// tests can feed track/snapshot updates without driving a real demuxer.
    func handleSnapshot(_ snap: MPVPlaybackSnapshot) {
        let pauseChanged = snap.isPaused != isPaused
        if isPlaying != snap.isPlaying { isPlaying = snap.isPlaying }
        if isPaused != snap.isPaused { isPaused = snap.isPaused }
        if isBuffering != snap.isBuffering { isBuffering = snap.isBuffering }
        if isEOF != snap.isEOF { isEOF = snap.isEOF }
        if snap.duration > 0 && timeline.durationSec != snap.duration {
            timeline.durationSec = snap.duration
        }
        let nextSpeed = snap.speed > 0 ? snap.speed : speed
        let speedChanged = abs(speed - nextSpeed) > 0.0001
        if speedChanged { speed = nextSpeed }
        if let recovered = VolumeModel.baseVolumeFromMpv(
            mpvVolume: snap.volume,
            boostPercent: volumeBoostPercent,
            muted: isMuted
        ), abs(baseVolume - recovered) > 0.01 {
            baseVolume = recovered
        }
        if let err = snap.errorMessage, !err.isEmpty, errorMessage != err {
            errorMessage = err
        }

        var subtitleTracksChanged = false
        if snap.tracks != lastTracks {
            lastTracks = snap.tracks
            let nextAudio = SubtitlePreference.realAudioTracks(from: snap.tracks)
            let nextSubs = SubtitlePreference.realSubtitleTracks(from: snap.tracks)
            if audioTracks != nextAudio { audioTracks = nextAudio }
            if subtitleTracks != nextSubs {
                subtitleTracks = nextSubs
                subtitleTracksChanged = true
            }
        }
        if selectedAudioTrackId != snap.audioTrackId { selectedAudioTrackId = snap.audioTrackId }

        // `sid` may stay unresolved (`auto`) right after file load; fall back to the track-list
        // selection flag so libmpv's own auto-selected subtitle track still flips rendering on.
        let snapshotSubtitleId = snap.subtitleTrackId
            ?? snap.tracks.first(where: { $0.kind == .subtitle && $0.isSelected })?.id
        if selectedSubtitleTrackId != snapshotSubtitleId {
            selectedSubtitleTrackId = snapshotSubtitleId
            syncSubtitleRenderingMode()
        } else if subtitleTracksChanged {
            // Same selected id but the track metadata (codec → bitmap vs. text) just arrived.
            syncSubtitleRenderingMode()
        }
        if chapters != snap.chapters { chapters = snap.chapters }
        if videoParams != snap.videoParams {
            videoParams = snap.videoParams
            let nextHDR = Self.isHDRVideoParams(snap.videoParams)
            if isHDRContent != nextHDR { isHDRContent = nextHDR }
        }
        if audioParams != snap.audioParams { audioParams = snap.audioParams }
        logAudioDiagnosticsIfNeeded(for: snap)

        if snap.isPaused && !snap.isBuffering,
           pauseChanged || (timeline.networkSpeedBytesPerSec > 0 && hasSpeedSampleBaseline && nowProvider() - lastSpeedSampleTime > 3.0) {
            resetNetworkSpeedSampleWindow()
        }

        if showDetailsPanel {
            refreshDetailsSnapshot(from: snap)
        }

        if let item = currentItem {
            persistTechSpecsIfChanged(from: snap, item: item)
            applyAutoWindowFitIfNeeded(for: item, params: snap.videoParams)
            applyAutoFullscreenIfNeeded(isPlaying: snap.isPlaying)
            restoreTrackSelectionsIfNeeded(for: item, tracks: snap.tracks)
        }

        if pauseChanged {
            if snap.isPaused {
                revealBothBars()
            } else {
                scheduleControlsAutoHide()
            }
            if let reporter = activeReporter {
                let pos = timeline.positionSec
                let dur = timeline.durationSec > 0 ? timeline.durationSec : nil
                let paused = snap.isPaused
                Task {
                    await reporter.tick(position: pos, duration: dur, paused: paused)
                }
            }
            danmakuController.syncClock(
                positionMs: timeline.positionMs,
                speed: speed,
                isFrozen: snap.isPaused || isBuffering,
                uptime: nowProvider()
            )
            pushNowPlaying(force: true)
        } else if speedChanged {
            danmakuController.syncClock(
                positionMs: timeline.positionMs,
                speed: speed,
                isFrozen: isPaused || isBuffering,
                uptime: nowProvider()
            )
            pushNowPlaying(force: true)
        }
    }

    /// Logs the audio output driver libmpv actually opened, once per loaded item, so field
    /// logs show whether `--ao` fell through to the system driver (e.g. `coreaudio`).
    ///
    /// The driver name arrives through `snap.currentAudioOutput` (observed `current-ao`) rather
    /// than a synchronous `mpv_get_property_string`: a fast start reports `aid` tens of
    /// milliseconds before the CoreAudio driver finishes opening, and querying once up front
    /// locked the item into a bogus `ao=unavailable` line.
    private func logAudioDiagnosticsIfNeeded(for snap: MPVPlaybackSnapshot) {
        guard let key = activeItemKey, audioDiagnosticsLoggedKey != key else { return }
        guard snap.audioTrackId != nil || snap.audioParams.sampleRate > 0 else { return }

        let aid = snap.audioTrackId.map(String.init) ?? "none"
        let codec = snap.audioTracks.first(where: { $0.id == snap.audioTrackId })?.codec ?? "unknown"

        if let ao = validAudioOutput(snap.currentAudioOutput) {
            audioDiagnosticsLoggedKey = key
            appState.log.info(
                "lexinema.playback",
                "Audio output ready: ao=\(ao) aid=\(aid) codec=\(codec) volume=\(Int(snap.volume.rounded()))"
            )
            return
        }

        // Driver not open yet. Warn at most once if playback is genuinely advancing without it,
        // but never lock the item: a late `current-ao` still gets its `ready` line.
        guard snap.audioTrackId != nil,
              !snap.isPaused,
              !snap.isBuffering,
              timeline.positionMs >= 1500,
              audioUnavailableWarningLoggedKey != key else { return }
        audioUnavailableWarningLoggedKey = key
        appState.log.warn(
            "lexinema.playback",
            "Audio output still unavailable after playback started: aid=\(aid) codec=\(codec)"
        )
    }

    /// `current-ao` trimmed; blank values and the old `"unavailable"` placeholder count as absent.
    private func validAudioOutput(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "unavailable" else { return nil }
        return trimmed
    }

    private func refreshDetailsSnapshot(from snap: MPVPlaybackSnapshot) {
        var next = detailsSnapshot
        next.durationSec = snap.duration
        next.width = snap.videoParams.width
        next.height = snap.videoParams.height
        next.fps = snap.estimatedFps
        next.videoBitrate = snap.videoBitrate
        next.audioBitrate = snap.audioBitrate
        next.pixelFormat = snap.videoParams.pixelFormat
        next.hwPixelFormat = snap.videoParams.hwPixelFormat
        next.hwdecCurrent = snap.hwdecCurrent
        next.gamma = snap.videoParams.gamma
        next.primaries = snap.videoParams.primaries
        next.colormatrix = snap.videoParams.colormatrix
        next.sigPeak = snap.videoParams.sigPeak
        next.colorLevels = snap.videoParams.colorlevels
        next.audioChannels = snap.audioParams.hrChannels
        next.audioChannelCount = snap.audioParams.channelCount
        next.audioSampleRate = snap.audioParams.sampleRate
        next.cacheDurationSec = max(0, timeline.bufferedSec - timeline.positionSec)
        next.cacheSpeedBytesPerSec = timeline.networkSpeedBytesPerSec
        if let activeAudio = audioTracks.first(where: { $0.id == snap.audioTrackId }) {
            next.audioCodec = activeAudio.codec ?? ""
        }
        if let activeVideo = snap.videoTracks.first {
            next.videoCodec = activeVideo.codec ?? ""
        }
        if detailsSnapshot != next {
            detailsSnapshot = next
        }
    }

    // MARK: - Post-playback tech specs sidecar cache (C1)

    /// Pure mapping from runtime MPV playback snapshot + details snapshot into `MediaTechSpecs`.
    /// Never leaks loopback (`127.0.0.1` / `localhost`) cache-proxy URLs or URL credentials/tokens.
    public nonisolated static func makeTechSpecs(
        from details: PlaybackDetailsSnapshot,
        snapshot: MPVPlaybackSnapshot,
        item: QueueItem
    ) -> MediaTechSpecs {
        makeTechSpecs(from: details, snapshot: snapshot, item: item, resolvedTarget: nil)
    }

    nonisolated static func makeTechSpecs(
        from details: PlaybackDetailsSnapshot,
        snapshot: MPVPlaybackSnapshot,
        item: QueueItem,
        resolvedTarget: StreamTarget?
    ) -> MediaTechSpecs {
        let rawContainer = details.formatContainer()
        let container: String? = (rawContainer == "—" || rawContainer.isEmpty) ? nil : rawContainer

        let sizeBytes: Int64? = {
            if let s = details.fileSizeBytes, s > 0 { return Int64(s) }
            if let known = resolvedTarget?.knownLength, known > 0 { return known }
            if let known = item.target.knownLength, known > 0 { return known }
            return nil
        }()

        let effectiveVideoBitrate = snapshot.videoBitrate > 0 ? snapshot.videoBitrate : details.videoBitrate
        let effectiveAudioBitrate = snapshot.audioBitrate > 0 ? snapshot.audioBitrate : details.audioBitrate
        let combinedBitrate = Int64(max(0, effectiveVideoBitrate)) + Int64(max(0, effectiveAudioBitrate))
        let totalBitrate: Int64? = combinedBitrate > 0 ? combinedBitrate : nil

        let sanitizedPath = MediaDetailTechSpecsHelper.sanitizedDisplayPath(candidates: [
            item.target.localPath,
            resolvedTarget?.localPath,
            item.target.url,
            resolvedTarget?.url,
        ])

        let nonEmpty: (String?) -> String? = { raw in
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }

        let activeVideoTrack = snapshot.videoTracks.first(where: \.isSelected) ?? snapshot.videoTracks.first
        let vp = snapshot.videoParams
        let hwFmt = (nonEmpty(vp.hwPixelFormat) ?? nonEmpty(details.hwPixelFormat))?.lowercased() ?? ""
        let swFmt = (nonEmpty(vp.pixelFormat) ?? nonEmpty(details.pixelFormat))?.lowercased() ?? ""
        let bitDepth: Int? = MediaTechSpecFormatter.parseBitDepth(hwFmt.isEmpty ? swFmt : hwFmt)
            ?? (!hwFmt.isEmpty && !swFmt.isEmpty ? MediaTechSpecFormatter.parseBitDepth(swFmt) : nil)

        let primaries = nonEmpty(vp.primaries) ?? nonEmpty(details.primaries)
        let gamma = nonEmpty(vp.gamma) ?? nonEmpty(details.gamma)
        let colormatrix = nonEmpty(vp.colormatrix) ?? nonEmpty(details.colormatrix)
        let sigPeak = vp.sigPeak > 0 ? vp.sigPeak : details.sigPeak
        let colorLevels = nonEmpty(vp.colorlevels) ?? nonEmpty(details.colorLevels)

        let cmLower = (colormatrix ?? "").lowercased()
        let gLower = (gamma ?? "").lowercased()
        let videoRange: String?
        let videoRangeType: String?
        if cmLower == "dolbyvision" || cmLower.contains("dolby") {
            videoRange = "Dolby Vision"
            videoRangeType = "DOVI"
        } else if gLower == "pq" || gLower == "smpte2084" {
            videoRange = "HDR"
            videoRangeType = "HDR10"
        } else if gLower == "hlg" || gLower == "arib-std-b67" {
            videoRange = "HDR"
            videoRangeType = "HLG"
        } else if sigPeak > 1.05 {
            videoRange = "HDR"
            videoRangeType = "HDR"
        } else if gamma != nil || primaries != nil || colormatrix != nil || colorLevels != nil {
            videoRange = "SDR"
            videoRangeType = "SDR"
        } else {
            videoRange = nil
            videoRangeType = nil
        }

        let videoWidth = vp.width > 0 ? vp.width : (details.width > 0 ? details.width : nil)
        let videoHeight = vp.height > 0 ? vp.height : (details.height > 0 ? details.height : nil)
        let videoFps = snapshot.estimatedFps > 0 ? snapshot.estimatedFps : (details.fps > 0 ? details.fps : nil)
        let videoCodec = nonEmpty(details.videoFormat)
            ?? nonEmpty(activeVideoTrack?.codec)
            ?? nonEmpty(details.videoCodec)

        let candidateVideo = MediaVideoStreamInfo(
            codec: videoCodec,
            width: videoWidth,
            height: videoHeight,
            bitDepth: bitDepth,
            frameRate: videoFps,
            bitrate: effectiveVideoBitrate > 0 ? Int64(effectiveVideoBitrate) : nil,
            videoRange: videoRange,
            videoRangeType: videoRangeType,
            colorPrimaries: primaries,
            colorTransfer: gamma,
            colorSpace: colormatrix
        )
        let video: MediaVideoStreamInfo? = candidateVideo.isEmpty ? nil : candidateVideo

        let audioTracks = snapshot.tracks.filter { $0.kind == .audio }
        let audioStreams: [MediaAudioStreamInfo] = audioTracks.map { track in
            let isActive = (snapshot.audioTrackId != nil && track.id == snapshot.audioTrackId) || track.isSelected
            let chCount: Int? = isActive
                ? (snapshot.audioParams.channelCount > 0 ? snapshot.audioParams.channelCount : (details.audioChannelCount > 0 ? details.audioChannelCount : nil))
                : nil
            let chLayout: String? = isActive
                ? (nonEmpty(snapshot.audioParams.hrChannels) ?? nonEmpty(details.audioChannels))
                : nil
            let sr: Int? = isActive
                ? (snapshot.audioParams.sampleRate > 0 ? snapshot.audioParams.sampleRate : (details.audioSampleRate > 0 ? details.audioSampleRate : nil))
                : nil
            let br: Int64? = isActive && effectiveAudioBitrate > 0 ? Int64(effectiveAudioBitrate) : nil
            return MediaAudioStreamInfo(
                codec: nonEmpty(track.codec) ?? (isActive ? nonEmpty(details.audioCodec) : nil),
                channels: chCount,
                channelLayout: chLayout,
                language: nonEmpty(track.lang),
                sampleRate: sr,
                bitrate: br,
                isDefault: track.isDefault,
                title: nonEmpty(track.title)
            )
        }

        let subtitleStreams: [MediaSubtitleStreamInfo] = snapshot.tracks
            .filter { $0.kind == .subtitle }
            .map { track in
                MediaSubtitleStreamInfo(
                    codec: nonEmpty(track.codec),
                    language: nonEmpty(track.lang),
                    isExternal: track.isExternal,
                    isDefault: track.isDefault,
                    isForced: track.isForced,
                    title: nonEmpty(track.title)
                )
            }

        return MediaTechSpecs(
            container: container,
            sizeBytes: sizeBytes,
            bitrate: totalBitrate,
            filePath: sanitizedPath,
            video: video,
            audioStreams: audioStreams,
            subtitleStreams: subtitleStreams,
            sourceLabel: "MPV"
        )
    }

    func persistTechSpecsIfChanged(from snap: MPVPlaybackSnapshot, item: QueueItem) {
        let hasVideoCodec = (snap.videoTracks.first?.codec?.isEmpty == false)
            || !detailsSnapshot.videoFormat.isEmpty
            || !detailsSnapshot.videoCodec.isEmpty
        let hasTracks = !snap.tracks.isEmpty
        guard hasVideoCodec || hasTracks else { return }

        let specs = Self.makeTechSpecs(
            from: detailsSnapshot,
            snapshot: snap,
            item: item,
            resolvedTarget: activeStreamTarget
        )
        guard !specs.isEmpty else { return }

        let keys = resolveTechSpecsCacheKeys(for: item)
        guard !keys.isEmpty else { return }

        var changedKeys: [String] = []
        for key in keys where lastPersistedTechSpecsByKey[key] != specs {
            lastPersistedTechSpecsByKey[key] = specs
            changedKeys.append(key)
        }
        guard !changedKeys.isEmpty else { return }

        let cache = techSpecsCache
        Task.detached(priority: .utility) {
            for key in changedKeys {
                await cache.store(specs, forKey: key)
            }
        }
    }

    private func resolveTechSpecsCacheKeys(for item: QueueItem) -> [String] {
        var keys: [String] = []
        var seen = Set<String>()
        let appendUnique: (String) -> Void = { key in
            if !key.isEmpty && seen.insert(key).inserted {
                keys.append(key)
            }
        }

        let kind = item.sourceType.map { SourceKind.fromString($0) }
        if let sid = item.sourceId, !sid.isEmpty,
           let rid = item.remoteItemId, !rid.isEmpty,
           kind?.isServer == true {
            for key in MediaTechSpecsCacheKeys.remoteWriteKeys(sourceId: sid, itemId: rid, versionId: activeMediaSourceId) {
                appendUnique(key)
            }
        }

        if item.key.hasPrefix("db:"),
           let versionId = Int(item.key.dropFirst("db:".count)),
           let version = appState.library.media.versionById(versionId) {
            appendUnique(MediaTechSpecsCacheKeys.localKey(for: version))
            if let serverCfg = appState.sources.sources.first(where: {
                $0.kind.isServer && appState.sources.rowId(for: $0.id) == version.sourceId
            }) {
                for key in MediaTechSpecsCacheKeys.remoteWriteKeys(
                    sourceId: serverCfg.id,
                    itemId: version.remoteKey,
                    versionId: activeMediaSourceId
                ) {
                    appendUnique(key)
                }
            }
        } else if let localPath = item.target.localPath,
                  !localPath.isEmpty,
                  let sid = item.sourceId,
                  !sid.isEmpty,
                  Int(sid) != nil {
            appendUnique(MediaTechSpecsCache.localKey(sourceId: sid, remoteKey: localPath))
        }

        return keys
    }

    private func handleEndFile(_ event: MPVEndFileEvent) {
        let current = currentItem
        let isRemote = (activeStreamTarget?.localPath ?? current?.target.localPath) == nil && isRemoteStream
        let isPrematureEOF = isRemote
            && event.reason == .eof
            && timeline.durationSec > 30
            && timeline.positionSec > 1
            && timeline.positionSec < timeline.durationSec - 10

        if isRemote && (event.reason == .error || isPrematureEOF),
           let item = current,
           streamRecoveryAttempts < 2 {
            attemptRemoteStreamRecovery(for: item, reason: event)
            return
        }

        if event.reason == .error {
            errorMessage = event.errorMessage ?? "Playback error"
            isPlaying = false
            isPaused = true
            return
        }
        guard event.reason == .eof else { return }

        streamRecoveryAttempts = 0
        if let item = current {
            markLocalPlayedIfPossible(item: item)
        }

        let next = Self.resolveNextIndexOnEOF(
            length: queue.count,
            currentIndex: currentIndex,
            mode: appState.settings.playbackMode,
            shuffleEnabled: shuffleEnabled
        )
        guard let next else {
            isPlaying = false
            isPaused = true
            isEOF = true
            revealBothBars()
            return
        }
        if next == currentIndex {
            seek(to: 0, exact: true)
            play()
        } else {
            jumpToQueueIndex(next)
        }
    }

    private func attemptRemoteStreamRecovery(for item: QueueItem, reason: MPVEndFileEvent) {
        streamRecoveryTask?.cancel()
        streamRecoveryAttempts += 1
        let attempt = streamRecoveryAttempts
        let resumePos = max(0, timeline.positionSec)
        lastRecoveryPositionSec = resumePos
        let delayNs: UInt64 = attempt == 1 ? 800_000_000 : 2_000_000_000
        let targetToInvalidate = activeStreamTarget ?? item.target
        let itemKey = item.key

        appState.log.warn(
            "lexinema.playback",
            "Remote stream ended unexpectedly (\(reason.reason)), retrying \(attempt)/2 at \(Int(resumePos))s"
        )
        showOSD(systemImage: "arrow.clockwise", text: "Reconnecting (\(attempt)/2)...")

        streamRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, !self.isTornDown, self.activeItemKey == itemKey else { return }

            self.appState.playbackCache.invalidateRedirect(for: targetToInvalidate)

            var freshTarget = targetToInvalidate
            var userAgent = self.activeCustomUserAgent
            let sourceTypeLower = item.sourceType?.lowercased()
            if (sourceTypeLower == "emby" || sourceTypeLower == "jellyfin"),
               let sourceId = item.sourceId,
               let remoteId = item.remoteItemId,
               let source = await self.resolveJellyfinEmbySource(sourceId: sourceId) {
                guard !Task.isCancelled, !self.isTornDown, self.activeItemKey == itemKey else { return }
                let requestedMediaSourceId = Self.extractMediaSourceId(from: item.target.url)
                    ?? Self.extractMediaSourceId(from: targetToInvalidate.url)
                if let resolved = await source.resolvePlaybackTarget(
                    itemId: remoteId,
                    mediaSourceId: requestedMediaSourceId
                ) {
                    freshTarget = resolved.target
                    userAgent = source.customUserAgent
                    self.activeCustomUserAgent = userAgent
                    self.activePlaySessionId = resolved.playSessionId
                }
            }

            guard !Task.isCancelled, !self.isTornDown, self.activeItemKey == itemKey else { return }
            self.openResolvedTarget(
                item: item,
                target: freshTarget,
                startSeconds: resumePos,
                userAgent: userAgent
            )
        }
    }

    // MARK: - Pure EOF Decision Helper (unit-testable)

    public static func resolveNextIndexOnEOF(
        length: Int,
        currentIndex: Int,
        mode: PlaybackMode,
        shuffleEnabled: Bool,
        randomIndex: ((Int) -> Int)? = nil
    ) -> Int? {
        guard length > 0, currentIndex >= 0, currentIndex < length else { return nil }
        if mode == .singleOnce { return nil }
        if mode == .singleLoop { return currentIndex }
        if shuffleEnabled && length > 1 {
            let pick = randomIndex?(length) ?? Int.random(in: 0..<length)
            if pick == currentIndex {
                return (currentIndex + 1) % length
            }
            return min(max(pick, 0), length - 1)
        }
        return PlaybackPlaylist.nextIndexOnCompletion(length: length, currentIndex: currentIndex, mode: mode)
    }

    // MARK: - Window Sizing & Fullscreen

    private func applyAutoWindowFitIfNeeded(for item: QueueItem, params: MPVVideoParams) {
        guard appState.settings.autoFitWindow,
              autoFittedItemKey != item.key,
              params.width > 0, params.height > 0,
              !isFullscreen, !isPiP else { return }
        autoFittedItemKey = item.key

        let targetWidth = Double(params.displayWidth > 0 ? params.displayWidth : params.width)
        let targetHeight = Double(params.displayHeight > 0 ? params.displayHeight : params.height)
        guard targetWidth > 0, targetHeight > 0 else { return }

        let visible = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let maxW = Double(visible.width) * 0.85
        let maxH = Double(visible.height) * 0.85
        let scale = min(1.0, min(maxW / targetWidth, maxH / targetHeight))
        let w = max(480.0, (targetWidth * scale).rounded())
        let h = max(270.0, (targetHeight * scale).rounded())

        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.appState.windowHost.resizePlayer(width: w, height: h)
        }
    }

    private func applyAutoFullscreenIfNeeded(isPlaying: Bool) {
        guard isPlaying,
              appState.settings.autoFullscreenOnPlay,
              !autoFullscreenApplied,
              !isFullscreen else { return }
        autoFullscreenApplied = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.appState.windowHost.setPlayerFullscreen(true)
        }
    }

    // MARK: - Transport & Controls

    public func togglePlayPause() {
        if isPaused {
            play()
        } else {
            pause()
        }
    }

    public func play() {
        pausedByWordHover = false
        if let playCallbackOverride {
            playCallbackOverride()
        } else {
            engine?.play()
        }
        isPaused = false
        isPlaying = true
        scheduleControlsAutoHide()
        pushNowPlaying(force: true)
    }

    public func pause() {
        if let pauseCallbackOverride {
            pauseCallbackOverride()
        } else {
            engine?.pause()
        }
        isPaused = true
        isPlaying = false
        revealBothBars()
        pushNowPlaying(force: true)
    }

    public func seek(to seconds: TimeInterval, exact: Bool = false) {
        let prevPos = timeline.positionSec
        let clamped = max(0, timeline.durationSec > 0 ? min(seconds, timeline.durationSec) : seconds)
        timeline.positionSec = clamped
        timeline.scrubbingPositionSec = nil
        engine?.seek(to: clamped, exact: exact)
        let posMs = Int((clamped * 1000.0).rounded())
        danmakuController.rebuildWindow(at: posMs)
        danmakuController.syncClock(
            positionMs: posMs,
            speed: speed,
            isFrozen: isPaused || isBuffering,
            uptime: nowProvider()
        )
        if !cues.isEmpty {
            let nextIdx = SentenceNavigation.sentenceIndex(at: clamped, in: cues)
            currentCueIndex = nextIdx
            if abs(clamped - prevPos) > 5.0,
               appState.settings.learningMode,
               appState.settings.showSubtitleTranslation,
               nextIdx >= 0 {
                let targetLang = appState.settings.translationTargetLanguage
                let upcoming = Array(cues.dropFirst(nextIdx + 1).prefix(5).map(\.plainText))
                let prefetch = appState.translationPrefetch
                Task.detached(priority: .utility) {
                    await prefetch.replaceWindow(upcoming, to: targetLang)
                }
            }
        }
        if let reporter = activeReporter {
            let dur = timeline.durationSec > 0 ? timeline.durationSec : nil
            let paused = isPaused
            Task {
                await reporter.tick(position: clamped, duration: dur, paused: paused, isSeek: true)
            }
        }
        pushNowPlaying(force: true)
    }

    public func seekRelative(seconds: Double) {
        let target = timeline.positionSec + seconds
        seek(to: target)
        let label = seconds >= 0 ? "+\(Int(seconds.rounded()))s" : "\(Int(seconds.rounded()))s"
        showOSD(systemImage: seconds >= 0 ? "goforward.10" : "gobackward.10", text: label)
    }

    public func setBaseVolume(_ newValue: Double) {
        let clamped = min(max(newValue, 0.0), 100.0)
        baseVolume = clamped
        if clamped > 0 && isMuted {
            isMuted = false
        }
        appState.settings.volume = clamped
        engine?.setVolume(effectiveVolume)
        showOSD(
            systemImage: isMuted || effectiveVolume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
            text: "\(Int(effectiveVolume.rounded()))%"
        )
    }

    public func adjustVolume(delta: Double) {
        setBaseVolume(baseVolume + delta)
    }

    public func setVolumeBoostPercent(_ percent: Int) {
        volumeBoostPercent = min(max(percent, 0), VolumeModel.maxBoostPercent)
        engine?.setVolume(effectiveVolume)
        showOSD(systemImage: "speaker.wave.3.fill", text: "\(Int(effectiveVolume.rounded()))%")
    }

    public func toggleMute() {
        let next = VolumeModel.toggleMute(
            muted: isMuted,
            currentBase: baseVolume,
            previousBase: preMuteVolume
        )
        if !isMuted {
            preMuteVolume = baseVolume > 0 ? baseVolume : 100.0
        }
        isMuted = next.muted
        baseVolume = next.base
        engine?.setVolume(effectiveVolume)
        showOSD(
            systemImage: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
            text: isMuted ? "Muted" : "\(Int(effectiveVolume.rounded()))%"
        )
    }

    public func setSpeed(_ newSpeed: Double) {
        let clamped = min(max(newSpeed, 0.25), 4.0)
        speed = clamped
        engine?.setSpeed(clamped)
        if appState.settings.rememberSpeed {
            appState.settings.playbackSpeed = clamped
        }
        showOSD(systemImage: "speedometer", text: String(format: "%.2gx", clamped))
    }

    public func stepSpeed(up: Bool) {
        let presets = Self.speedPresets
        if up {
            let next = presets.first(where: { $0 > speed + 0.01 }) ?? presets.last ?? 2.0
            setSpeed(next)
        } else {
            let next = presets.last(where: { $0 < speed - 0.01 }) ?? presets.first ?? 0.5
            setSpeed(next)
        }
    }

    public func playNextEpisode() {
        if let idx = EpisodeNeighbour.nextIndex(in: queue, from: currentIndex) {
            jumpToQueueIndex(idx)
        }
    }

    public func playPreviousEpisode() {
        if let idx = EpisodeNeighbour.previousIndex(in: queue, from: currentIndex) {
            jumpToQueueIndex(idx)
        }
    }

    public func jumpToQueueIndex(_ index: Int) {
        _ = appState.playbackQueue.jumpTo(index: index)
    }

    public func toggleFullscreen() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let target = !self.isFullscreen
            _ = await self.appState.windowHost.setPlayerFullscreen(target)
            self.isFullscreen = self.appState.windowHost.playerFullscreen
        }
    }

    public func togglePiP() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.appState.windowHost.inPictureInPicture {
                _ = await self.appState.windowHost.exitPictureInPicture()
            } else {
                let ratio = self.videoParams.displayAspectRatio > 0 ? self.videoParams.displayAspectRatio : (16.0 / 9.0)
                _ = await self.appState.windowHost.enterPictureInPicture(aspectRatio: ratio)
            }
            self.isPiP = self.appState.windowHost.inPictureInPicture
            self.isPinned = self.appState.windowHost.playerAlwaysOnTop || self.isPiP
        }
    }

    public func toggleAlwaysOnTop() {
        let target = !isPinned
        isPinned = target
        appState.settings.playerAlwaysOnTop = target
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.appState.windowHost.setPlayerAlwaysOnTop(target)
        }
        showOSD(systemImage: target ? "pin.fill" : "pin.slash", text: target ? "Pinned" : "Unpinned")
    }

    public func closeWindow() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.teardown()
            await self.appState.windowHost.closePlayer()
        }
    }

    // MARK: - Drawers / Popovers / Chrome visibility

    public func toggleDrawer(_ kind: PlayerDrawerKind) {
        if activeDrawer == kind {
            activeDrawer = nil
            if activePopover == .drawers {
                activePopover = nil
            }
        } else {
            activeDrawer = kind
            activePopover = nil
        }
        revealBothBars()
    }

    public func togglePopover(_ kind: PlayerPopoverKind) {
        if activePopover == kind {
            activePopover = nil
        } else {
            activePopover = kind
            showDetailsPanel = false
        }
        revealBothBars()
    }

    public func dismissAllOverlays() -> Bool {
        if dictionarySheetPresented {
            dictionarySheetPresented = false
            return true
        }
        if hoverWord != nil {
            dismissHoverCard(resumeIfPausedByHover: true)
            return true
        }
        if activePopover != nil {
            activePopover = nil
            return true
        }
        if showDetailsPanel {
            showDetailsPanel = false
            return true
        }
        if activeDrawer != nil {
            activeDrawer = nil
            return true
        }
        return false
    }

    public func onPointerActivity(inTopZone: Bool = false, inBottomZone: Bool = false) {
        pointerInTopZone = inTopZone
        pointerInBottomZone = inBottomZone
        lastPointerActivityUptime = nowProvider()

        if appState.settings.autoHideControls {
            if inTopZone && !topBarVisible {
                topBarVisible = true
            }
            if inBottomZone && !bottomBarVisible {
                bottomBarVisible = true
            }
        } else {
            if !topBarVisible { topBarVisible = true }
            if !bottomBarVisible { bottomBarVisible = true }
        }
        scheduleControlsAutoHide()
    }

    public func onPointerExitedWindow() {
        pointerInTopZone = false
        pointerInBottomZone = false
        lastPointerActivityUptime = nowProvider()
        scheduleControlsAutoHide()
    }

    public func revealBothBars() {
        if !topBarVisible { topBarVisible = true }
        if !bottomBarVisible { bottomBarVisible = true }
        lastPointerActivityUptime = nowProvider()
        scheduleControlsAutoHide()
    }

    private func scheduleControlsAutoHide() {
        let mustStayVisible = isPaused
            || activeDrawer != nil
            || activePopover != nil
            || showDetailsPanel
            || hoverWord != nil
            || dictionarySheetPresented
        guard !mustStayVisible else {
            topHideTask?.cancel()
            topHideTask = nil
            bottomHideTask?.cancel()
            bottomHideTask = nil
            if !topBarVisible { topBarVisible = true }
            if !bottomBarVisible { bottomBarVisible = true }
            return
        }

        let now = nowProvider()
        let delaySec = Double(controlsHideNs) / 1_000_000_000.0
        let deadline = now + delaySec

        if topBarVisible && !pointerInTopZone {
            topHideDeadlineUptime = deadline
            if topHideTask == nil {
                topHideTask = Task { @MainActor [weak self] in
                    while let self, !Task.isCancelled {
                        let remaining = self.topHideDeadlineUptime - self.nowProvider()
                        if remaining > 0.005 {
                            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000.0))
                            continue
                        }
                        break
                    }
                    guard let self else { return }
                    self.topHideTask = nil
                    guard !Task.isCancelled,
                          !self.pointerInTopZone,
                          !self.isPaused,
                          self.activeDrawer == nil,
                          self.activePopover == nil,
                          !self.showDetailsPanel,
                          self.hoverWord == nil,
                          !self.dictionarySheetPresented else { return }
                    if self.topBarVisible { self.topBarVisible = false }
                }
            }
        } else {
            topHideTask?.cancel()
            topHideTask = nil
        }

        if bottomBarVisible && !pointerInBottomZone {
            bottomHideDeadlineUptime = deadline
            if bottomHideTask == nil {
                bottomHideTask = Task { @MainActor [weak self] in
                    while let self, !Task.isCancelled {
                        let remaining = self.bottomHideDeadlineUptime - self.nowProvider()
                        if remaining > 0.005 {
                            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000.0))
                            continue
                        }
                        break
                    }
                    guard let self else { return }
                    self.bottomHideTask = nil
                    guard !Task.isCancelled,
                          !self.pointerInBottomZone,
                          !self.isPaused,
                          self.activeDrawer == nil,
                          self.activePopover == nil,
                          !self.showDetailsPanel,
                          self.hoverWord == nil,
                          !self.dictionarySheetPresented else { return }
                    if self.bottomBarVisible { self.bottomBarVisible = false }
                }
            }
        } else {
            bottomHideTask?.cancel()
            bottomHideTask = nil
        }
    }

    public func showOSD(systemImage: String, text: String) {
        let msg = PlayerOSDMessage(systemImage: systemImage, text: text)
        osdMessage = msg
        osdHideTask?.cancel()
        osdHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, !Task.isCancelled, self.osdMessage?.id == msg.id else { return }
            self.osdMessage = nil
        }
    }

    // MARK: - Keyboard Action Dispatch

    public func handleKeyAction(_ action: PlayerKeyAction) -> Bool {
        switch action {
        case .playPause:
            togglePlayPause()
        case .seek(let seconds):
            seekRelative(seconds: Double(seconds))
        case .volume(let delta):
            adjustVolume(delta: delta)
        case .toggleMute:
            toggleMute()
        case .toggleFullscreen:
            toggleFullscreen()
        case .escape:
            if dismissAllOverlays() {
                return true
            }
            if isFullscreen {
                toggleFullscreen()
            }
        case .previousSentence:
            return jumpToPreviousSentence()
        case .nextSentence:
            return jumpToNextSentence()
        case .repeatSentence:
            toggleRepeatCurrentSentence()
        case .toggleAlwaysOnTop:
            toggleAlwaysOnTop()
        case .toggleTranslation:
            toggleSubtitleTranslation()
        case .speedDown:
            stepSpeed(up: false)
        case .speedUp:
            stepSpeed(up: true)
        case .speedReset:
            setSpeed(1.0)
        case .videoVersions:
            showDetailsPanel.toggle()
            if showDetailsPanel { activePopover = nil }
        }
        return true
    }

    @discardableResult
    public func jumpToPreviousSentence() -> Bool {
        guard appState.settings.learningMode,
              let target = SentenceNavigation.previousTarget(cues: cues, position: timeline.positionSec) else {
            return false
        }
        seek(to: target, exact: true)
        showOSD(systemImage: "backward.frame.fill", text: "Prev Line")
        return true
    }

    @discardableResult
    public func jumpToNextSentence() -> Bool {
        guard appState.settings.learningMode,
              let target = SentenceNavigation.nextTarget(cues: cues, position: timeline.positionSec) else {
            return false
        }
        seek(to: target, exact: true)
        showOSD(systemImage: "forward.frame.fill", text: "Next Line")
        return true
    }

    public func toggleSubtitleTranslation() {
        appState.settings.showSubtitleTranslation.toggle()
        if appState.settings.showSubtitleTranslation && currentCueIndex >= 0 {
            translateCurrentAndPrefetch(startingAt: currentCueIndex)
        }
        showOSD(
            systemImage: appState.settings.showSubtitleTranslation ? "eye.fill" : "eye.slash.fill",
            text: appState.settings.showSubtitleTranslation ? "Translation On" : "Translation Hidden"
        )
    }

    public func toggleRepeatCurrentSentence() {
        guard !cues.isEmpty else { return }
        if loopingCueIndex != nil {
            loopingCueIndex = nil
            showOSD(systemImage: "repeat", text: "Loop Off")
            return
        }
        let idx = SentenceNavigation.sentenceIndex(at: timeline.positionSec, in: cues)
        guard idx >= 0 else { return }
        loopingCueIndex = idx
        seek(to: cues[idx].start, exact: true)
        showOSD(systemImage: "repeat.1", text: "Loop Line")
    }

    public func toggleLoopCue(at index: Int) {
        guard cues.indices.contains(index) else { return }
        if loopingCueIndex == index {
            loopingCueIndex = nil
            showOSD(systemImage: "repeat", text: "Loop Off")
        } else {
            loopingCueIndex = index
            seek(to: cues[index].start, exact: true)
            showOSD(systemImage: "repeat.1", text: "Loop Line")
        }
    }

    // MARK: - Segment Skip Controls

    public func skipActiveSegment() {
        let seg: MediaSegment?
        switch activeSegmentAction {
        case .showButton(let s), .countdown(let s, _), .skipNow(let s):
            seg = s
        case .none:
            seg = nil
        }
        guard let seg else { return }
        segmentSkip.markSkipped(seg)
        activeSegmentAction = .none
        seek(to: Double(seg.endMs) / 1000.0)
        showOSD(systemImage: "forward.fill", text: seg.isIntro ? "Skipped Intro" : "Skipped Outro")
    }

    public func cancelActiveSegmentCountdown() {
        if case .countdown(let seg, _) = activeSegmentAction {
            segmentSkip.cancelCountdown(for: seg)
            activeSegmentAction = .showButton(segment: seg)
        }
    }

    // MARK: - Word Hover Lookup State Machine (350ms debounce)

    public func onWordHoverBegan(rawWord: String, contextSentence: String) {
        guard appState.settings.wordHoverLookup else { return }
        let normalized = WordToken.normalize(rawWord)
        guard !normalized.isEmpty else { return }

        isHoveringWord = true
        hoverDismissTask?.cancel()
        hoverDebounceTask?.cancel()

        let debounce = hoverDebounceNs
        hoverDebounceTask = Task { @MainActor [weak self] in
            if debounce > 0 {
                try? await Task.sleep(nanoseconds: debounce)
            }
            guard let self, !Task.isCancelled, self.isHoveringWord else { return }

            // Auto-pause only when currently playing; remember ownership.
            if !self.isPaused {
                self.pause()
                self.pausedByWordHover = true
            }

            self.hoverWord = HoverWordState(
                rawWord: rawWord,
                normalizedWord: normalized,
                contextSentence: contextSentence,
                entry: nil,
                isLoading: true
            )
            self.revealBothBars()

            do {
                let entry = try await self.appState.dictionary.lookup(normalized)
                guard !Task.isCancelled,
                      self.hoverWord?.normalizedWord == normalized else { return }
                self.hoverWord?.entry = entry
                self.hoverWord?.isLoading = false
            } catch {
                guard !Task.isCancelled,
                      self.hoverWord?.normalizedWord == normalized else { return }
                self.hoverWord?.isLoading = false
                self.hoverWord?.errorMessage = "\(error)"
            }
        }
    }

    public func onWordHoverEnded() {
        isHoveringWord = false
        hoverDebounceTask?.cancel()
        scheduleHoverDismiss()
    }

    public func onHoverCardEntered() {
        isHoveringCard = true
        hoverDismissTask?.cancel()
    }

    public func onHoverCardExited() {
        isHoveringCard = false
        scheduleHoverDismiss()
    }

    private func scheduleHoverDismiss() {
        hoverDismissTask?.cancel()
        guard !isHoveringWord, !isHoveringCard, !dictionarySheetPresented else { return }
        let dismissDelay = hoverDismissNs
        hoverDismissTask = Task { @MainActor [weak self] in
            if dismissDelay > 0 {
                try? await Task.sleep(nanoseconds: dismissDelay)
            }
            guard let self, !Task.isCancelled,
                  !self.isHoveringWord, !self.isHoveringCard,
                  !self.dictionarySheetPresented else { return }
            self.dismissHoverCard(resumeIfPausedByHover: true)
        }
    }

    public func dismissHoverCard(resumeIfPausedByHover: Bool) {
        hoverDebounceTask?.cancel()
        hoverDismissTask?.cancel()
        isHoveringWord = false
        isHoveringCard = false
        hoverWord = nil

        if resumeIfPausedByHover && pausedByWordHover {
            pausedByWordHover = false
            play()
        } else if !resumeIfPausedByHover {
            pausedByWordHover = false
        }
        scheduleControlsAutoHide()
    }

    public func openDictionaryModal(from state: HoverWordState) {
        hoverDismissTask?.cancel()
        selectedDictionaryWord = state.normalizedWord
        selectedDictionaryContext = state.contextSentence
        selectedDictionaryEntry = state.entry
        dictionarySheetPresented = true
        if state.entry == nil {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let entry = try? await self.appState.dictionary.lookup(state.normalizedWord) {
                    self.selectedDictionaryEntry = entry
                }
            }
        }
    }

    public func speakWord(_ word: String, audioUrlString: String? = nil) {
        Task {
            if let urlStr = audioUrlString, let url = URL(string: urlStr), !urlStr.isEmpty {
                do {
                    try await appState.tts.playURL(url)
                    return
                } catch {
                    // Fallback to synthesized Edge TTS below.
                }
            }
            try? await appState.tts.speak(word, chinese: false)
        }
    }

    // MARK: - Tracks, Subtitles & Style

    public func selectAudioTrack(id: Int?) {
        selectedAudioTrackId = id
        engine?.selectAudioTrack(id: id)
        if let item = currentItem, let (srcId, remoteKey) = trackMemoryKey(for: item) {
            let ordinal = id.flatMap { trackId in audioTracks.firstIndex(where: { $0.id == trackId }) }
            appState.trackSelections.saveAudio(srcId, remoteKey, ordinal)
        }
    }

    public func selectSubtitleTrack(id: Int?) {
        selectedSubtitleTrackId = id
        engine?.selectSubtitleTrack(id: id)
        if let item = currentItem, let (srcId, remoteKey) = trackMemoryKey(for: item) {
            let ordinal = id.flatMap { trackId in subtitleTracks.firstIndex(where: { $0.id == trackId }) }
            appState.trackSelections.saveSubtitle(srcId, remoteKey, ordinal: ordinal, path: nil)
        }
        syncSubtitleRenderingMode()
    }

    public func setSubtitleDelay(_ delaySec: Double) {
        let clamped = max(-60.0, min(delaySec, 60.0))
        subtitleDelaySec = (clamped * 10).rounded() / 10.0
        engine?.setSubtitleDelay(subtitleDelaySec)
    }

    /// Reconciles libmpv subtitle rendering with the app's subtitle UI state.
    ///
    /// libmpv starts with `sub-visibility=no` (learning-overlay default), so every path that
    /// changes which track is rendered — libmpv auto-selection, restored track memory,
    /// preferred-language auto-pick, manual switching, learning-mode toggling — must call this
    /// to keep the two renderers from fighting (nothing shown vs. doubled subtitles).
    public func syncSubtitleRenderingMode() {
        guard let engine else { return }
        if shouldRenderLearningOverlay {
            // The SwiftUI learning overlay draws the text cues; hide libmpv's own subtitles.
            _ = engine.setProperty("sub-visibility", "no")
            _ = engine.setProperty("sub-ass", "no")
        } else {
            _ = engine.setProperty("sub-visibility", selectedSubtitleTrackId == nil ? "no" : "yes")
            applyPlayerSubtitleStyleToMpv()
        }
    }

    public func applyPlayerSubtitleStyleToMpv() {
        guard let engine else { return }
        let style = appState.settings.playerSubtitleStyle.clamped()
        _ = engine.setProperty("sub-scale", String(format: "%.2f", appState.settings.playerSubtitleScale))
        _ = engine.setProperty("sub-pos", String(format: "%.0f", max(0, 100.0 - style.positionPercent)))
        _ = engine.setProperty("sub-color", Self.mpvHexColor(argb: style.fontColor, alphaOverride: 1.0))
        _ = engine.setProperty("sub-back-color", Self.mpvHexColor(argb: style.backgroundColor, alphaOverride: style.backgroundOpacity))
        // Native rendering always keeps libass enabled so ASS/SSA subtitles keep their layout.
        // `sub-ass-override` then decides whether the user's player style or the ASS stylesheet wins.
        _ = engine.setProperty("sub-ass", "yes")
        _ = engine.setProperty("sub-ass-override", rawAssOverride ? "no" : "force")
    }

    private static func mpvHexColor(argb: UInt32, alphaOverride: Double) -> String {
        let a = Int((min(max(alphaOverride, 0), 1) * 255).rounded())
        let r = (argb >> 16) & 0xFF
        let g = (argb >> 8) & 0xFF
        let b = argb & 0xFF
        return String(format: "#%02X%02X%02X%02X", a, r, g, b)
    }

    private func restoreTrackSelectionsIfNeeded(for item: QueueItem, tracks: [MPVTrack]) {
        guard restoredTracksForItemKey != item.key, !tracks.isEmpty else { return }
        restoredTracksForItemKey = item.key

        let realAudio = SubtitlePreference.realAudioTracks(from: tracks)
        let realSubs = SubtitlePreference.realSubtitleTracks(from: tracks)

        var restoredSubtitleSelection = false
        if let (srcId, remoteKey) = trackMemoryKey(for: item) {
            let saved = appState.trackSelections.get(srcId, remoteKey)
            if let audioOrd = saved.audioOrdinal, realAudio.indices.contains(audioOrd) {
                selectedAudioTrackId = realAudio[audioOrd].id
                engine?.selectAudioTrack(id: realAudio[audioOrd].id)
            }
            if saved.subtitleRemembered {
                restoredSubtitleSelection = true
                if let extPath = saved.subtitlePath, !extPath.isEmpty {
                    engine?.addExternalSubtitle(path: extPath, select: true)
                } else if let subOrd = saved.subtitleOrdinal, realSubs.indices.contains(subOrd) {
                    let trackId = realSubs[subOrd].id
                    selectedSubtitleTrackId = trackId
                    engine?.selectSubtitleTrack(id: trackId)
                } else {
                    selectedSubtitleTrackId = nil
                    engine?.selectSubtitleTrack(id: nil)
                }
            }
        }

        if !restoredSubtitleSelection, appState.settings.autoSelectTrack {
            let preferred = SubtitleLanguage.fromWire(appState.settings.preferredSubtitleLanguages)
            if let choice = SubtitlePreference.pickSubtitleTrack(tracks: realSubs, preferred: preferred) {
                selectedSubtitleTrackId = choice.track.id
                engine?.selectSubtitleTrack(id: choice.track.id)
            }
        }

        // Track selection happened outside `selectSubtitleTrack(id:)`; without this the
        // engine keeps `sub-visibility=no` and non-learning playback shows no subtitles.
        syncSubtitleRenderingMode()
    }

    private func trackMemoryKey(for item: QueueItem) -> (Int, String)? {
        guard let srcStr = item.sourceId else { return nil }
        guard let srcId = Int(srcStr) ?? appState.sources.rowId(for: srcStr) else { return nil }
        let remoteKey = item.remoteItemId ?? item.target.localPath ?? item.target.url ?? item.key
        return (srcId, remoteKey)
    }

    // MARK: - Learning Subtitle Loading & Translation

    /// Internal (not private) so regression tests can drive remote subtitle loading offline.
    func loadSubtitlesForCurrentItem(
        _ item: QueueItem,
        serverSubtitles: [JellyfinExternalSubtitleStream] = [],
        resolvedSource: JellyfinEmbySource? = nil
    ) async {
        isLoadingSubtitles = true
        defer { isLoadingSubtitles = false }

        if let (srcId, remoteKey) = trackMemoryKey(for: item) {
            externalSubtitles = appState.externalSubtitles.forMedia(srcId, remoteKey)
            let saved = appState.trackSelections.get(srcId, remoteKey)
            if let extPath = saved.subtitlePath, FileManager.default.fileExists(atPath: extPath) {
                await loadSubtitleFile(at: extPath, registerInDb: false)
                return
            }
            if let firstExt = externalSubtitles.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                await loadSubtitleFile(at: firstExt.path, registerInDb: false)
                return
            }
        }

        // Emby / Jellyfin remote external text subtitles (NEVER invoke EmbeddedSubtitleReader on remote streams).
        // Remote items may carry a placeholder target (no url/localPath) until
        // `resolvePlaybackTarget` fills it in, so the source type — not `target.url` — decides.
        if item.target.localPath == nil {
            let sourceTypeLower = item.sourceType?.lowercased()
            guard sourceTypeLower == "emby" || sourceTypeLower == "jellyfin",
                  let sourceId = item.sourceId,
                  let remoteId = item.remoteItemId else { return }

            var candidates = serverSubtitles
            if candidates.isEmpty {
                let source: JellyfinEmbySource?
                if let resolvedSource {
                    source = resolvedSource
                } else {
                    source = await resolveJellyfinEmbySource(sourceId: sourceId)
                }
                if let source {
                    candidates = (try? await source.gateway.externalSubtitleStreams(itemId: remoteId)) ?? []
                }
            }
            guard !Task.isCancelled, activeItemKey == item.key, !candidates.isEmpty else { return }
            await loadPreferredRemoteExternalSubtitle(candidates, for: item, resolvedSource: resolvedSource)
            return
        }

        // Local container extraction via EmbeddedSubtitleReader.
        if let localPath = item.target.localPath, !localPath.isEmpty {
            let preferred = appState.settings.preferredSubtitleLanguages
            let srcTuple = trackMemoryKey(for: item)
            let detector = appState.languageDetector
            let cache = appState.subtitleTrackLanguages
            let learningEnabled = appState.settings.learningMode

            do {
                let loaded = try await appState.embeddedSubtitles.read(
                    mediaPath: localPath,
                    preferredLanguage: preferred == "auto" ? nil : preferred,
                    resolveTrackLanguages: { index in
                        guard let (srcId, remoteKey) = srcTuple else { return [:] }
                        let detected = await detectSubtitleTrackLanguages(
                            index: index,
                            detector: detector,
                            cache: cache,
                            sourceId: srcId,
                            remoteKey: remoteKey,
                            learningEnabled: learningEnabled
                        )
                        return detected.byTrackNumber
                    }
                )
                guard !Task.isCancelled, activeItemKey == item.key else { return }
                cues = loaded.cues
                currentCueIndex = SentenceNavigation.sentenceIndex(at: timeline.positionSec, in: cues)
                syncSubtitleRenderingMode()
                if appState.settings.showSubtitleTranslation && appState.settings.learningMode {
                    translateCurrentAndPrefetch(startingAt: max(0, currentCueIndex))
                }
            } catch {
                // No embedded text subtitle available — silently leave cues empty.
            }
        }
    }

    private func loadPreferredRemoteExternalSubtitle(
        _ streams: [JellyfinExternalSubtitleStream],
        for item: QueueItem,
        resolvedSource: JellyfinEmbySource?
    ) async {
        let supportedCodecs: Set<String> = ["srt", "subrip", "vtt", "webvtt", "ass", "ssa"]
        let textStreams = streams.filter { stream in
            if let codec = stream.codec?.lowercased(), !codec.isEmpty {
                return supportedCodecs.contains(codec)
            }
            let lower = stream.deliveryUrl.lowercased()
            return lower.contains(".srt") || lower.contains(".vtt") || lower.contains(".ass") || lower.contains(".ssa")
        }
        guard !textStreams.isEmpty else { return }

        let prefRaw = appState.settings.preferredSubtitleLanguages.lowercased()
        let picked = textStreams.first(where: {
            !prefRaw.isEmpty && prefRaw != "auto" && prefRaw.contains($0.language.lowercased())
        }) ?? textStreams.first!

        var deliveryUrl = picked.deliveryUrl
        if !deliveryUrl.hasPrefix("http://") && !deliveryUrl.hasPrefix("https://"),
           let sourceId = item.sourceId {
            let source: JellyfinEmbySource?
            if let resolvedSource {
                source = resolvedSource
            } else {
                source = await resolveJellyfinEmbySource(sourceId: sourceId)
            }
            if let source {
                deliveryUrl = await source.gateway.deliveryUrl(for: picked)
            }
        }
        guard !deliveryUrl.isEmpty, let url = URL(string: deliveryUrl) else { return }

        let headers = activeStreamTarget?.headers ?? item.target.headers
        var data: Data? = await appState.playbackCache.fetchThroughCache(deliveryUrl, headers: headers)
        if data?.isEmpty ?? true {
            // Cache miss (or empty proxy response): fetch directly with the same auth headers
            // as the media request (`X-Emby-Token` / `User-Agent`); servers reject a bare request.
            data = try? await appState.httpTransport.get(url, headers: headers).body
        }
        guard let data, !data.isEmpty, !Task.isCancelled, activeItemKey == item.key else { return }

        let ext: String = {
            let codec = picked.codec?.lowercased() ?? ""
            if codec == "subrip" { return "srt" }
            if codec == "webvtt" { return "vtt" }
            if supportedCodecs.contains(codec) { return codec }
            let urlExt = url.pathExtension.lowercased()
            return supportedCodecs.contains(urlExt) ? urlExt : "srt"
        }()

        let parseResult = await Task.detached(priority: .userInitiated) { () -> [SubtitleCue] in
            let text = TextEncodingService.decodeText(data)
            return SubtitleParsers.parseSubtitle(path: "remote.\(ext)", content: text)
        }.value
        guard !Task.isCancelled, activeItemKey == item.key else { return }

        let dir = appState.supportDirectory.appendingPathComponent("subtitles", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeKey = item.remoteItemId ?? UUID().uuidString
        let dest = dir.appendingPathComponent("remote_\(safeKey)_\(picked.index ?? 0).\(ext)")
        try? data.write(to: dest, options: .atomic)

        // Hand the file to libmpv even when our own parser produced no cues (ASS/VTT variants):
        // non-learning playback renders through mpv, not through the learning overlay.
        engine?.addExternalSubtitle(path: dest.path, select: true)

        cues = parseResult
        translations = [:]
        currentCueIndex = SentenceNavigation.sentenceIndex(at: timeline.positionSec, in: parseResult)
        syncSubtitleRenderingMode()
        subtitleStatusMessage = parseResult.isEmpty ? nil : "Loaded \(parseResult.count) lines"

        if appState.settings.showSubtitleTranslation && appState.settings.learningMode && !parseResult.isEmpty {
            translateCurrentAndPrefetch(startingAt: max(0, currentCueIndex))
        }
    }

    public func importExternalSubtitleWithPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = []
        panel.title = "Import Subtitle"
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let ext = url.pathExtension.lowercased()
        guard ["srt", "ass", "ssa", "vtt"].contains(ext) else {
            subtitleStatusMessage = "Unsupported subtitle format"
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.loadSubtitleFile(at: url.path, registerInDb: true)
        }
    }

    public func loadSubtitleFile(at path: String, registerInDb: Bool, origin: String = ExternalSubtitlesRepository.originManual) async {
        do {
            let content = try TextEncodingService.readTextFile(at: path)
            let parsed = SubtitleParsers.parseSubtitle(path: path, content: content)
            guard !parsed.isEmpty else {
                // Our parser could not turn the file into cues, but libmpv may still decode it
                // (e.g. ASS features the cue parser skips). Hand it to mpv so subtitles show.
                engine?.addExternalSubtitle(path: path, select: true)
                syncSubtitleRenderingMode()
                subtitleStatusMessage = "No subtitle cues found"
                return
            }
            cues = parsed
            translations = [:]
            currentCueIndex = SentenceNavigation.sentenceIndex(at: timeline.positionSec, in: parsed)
            let prefetch = appState.translationPrefetch
            Task.detached(priority: .utility) {
                await prefetch.reset()
            }
            engine?.addExternalSubtitle(path: path, select: true)
            syncSubtitleRenderingMode()
            subtitleStatusMessage = "Loaded \(parsed.count) lines"

            if registerInDb, let item = currentItem, let (srcId, remoteKey) = trackMemoryKey(for: item) {
                if !appState.externalSubtitles.existsPath(srcId, remoteKey, path) {
                    appState.externalSubtitles.add(
                        sourceId: srcId,
                        remoteKey: remoteKey,
                        path: path,
                        origin: origin,
                        language: "",
                        title: URL(fileURLWithPath: path).lastPathComponent
                    )
                }
                externalSubtitles = appState.externalSubtitles.forMedia(srcId, remoteKey)
                appState.trackSelections.saveSubtitle(srcId, remoteKey, ordinal: nil, path: path)
            }

            if appState.settings.showSubtitleTranslation && appState.settings.learningMode {
                translateCurrentAndPrefetch(startingAt: max(0, currentCueIndex))
            }
        } catch {
            subtitleStatusMessage = "Failed to read subtitle: \(error)"
        }
    }

    public func translateCurrentAndPrefetch(startingAt index: Int) {
        guard appState.settings.learningMode,
              appState.settings.showSubtitleTranslation,
              cues.indices.contains(index) else { return }
        let targetLang = appState.settings.translationTargetLanguage
        let text = cues[index].plainText
        let upcoming = Array(cues.dropFirst(index + 1).prefix(5).map(\.plainText))

        Task { @MainActor [weak self] in
            guard let self, !self.isTornDown else { return }
            if self.translations[index] == nil && !text.isEmpty {
                let translated = await self.appState.translator.translate(text, to: targetLang)
                if !translated.isEmpty && self.cues.indices.contains(index) {
                    self.translations[index] = translated
                }
            }
            if !upcoming.isEmpty {
                await self.appState.translationPrefetch.prefetch(upcoming, to: targetLang)
            }
        }
    }

    public func translateVisibleCues(around centerIndex: Int) {
        guard !cues.isEmpty else { return }
        let targetLang = appState.settings.translationTargetLanguage
        let start = max(0, centerIndex - 2)
        let end = min(cues.count, centerIndex + 10)
        Task { @MainActor [weak self] in
            guard let self, !self.isTornDown else { return }
            for idx in start..<end where self.translations[idx] == nil {
                let text = self.cues[idx].plainText
                guard !text.isEmpty else { continue }
                let translated = await self.appState.translator.translate(text, to: targetLang)
                if !translated.isEmpty {
                    self.translations[idx] = translated
                }
            }
        }
    }

    // MARK: - OpenSubtitles Search & Download

    public func searchOpenSubtitles(query: String? = nil, languages: String? = nil) {
        guard let item = currentItem else { return }
        let apiKey = appState.settings.openSubtitlesApiKey
        guard !apiKey.isEmpty else {
            subtitleStatusMessage = "Configure OpenSubtitles API key in Settings"
            return
        }
        isSearchingSubtitles = true
        subtitleStatusMessage = nil

        let lang = languages ?? appState.settings.subtitleSearchLanguages
        let client = OpenSubtitlesClient(
            apiKey: apiKey,
            username: appState.settings.openSubtitlesUsername,
            password: appState.settings.openSubtitlesPassword,
            transport: appState.httpTransport
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isSearchingSubtitles = false }
            let hash: String
            let fileSize: Int
            if let path = item.target.localPath, FileManager.default.fileExists(atPath: path) {
                hash = (try? movieHash(filePath: path)) ?? ""
                fileSize = PlaybackDetailsSnapshot.localFileSize(item.target) ?? 0
            } else {
                hash = ""
                fileSize = 0
            }
            let hits = await client.search(
                hash: hash,
                fileSize: fileSize,
                fileName: query ?? item.title,
                languages: lang == "auto" ? "zh-CN,en" : lang
            )
            self.openSubtitlesHits = hits
            self.subtitleStatusMessage = hits.isEmpty ? "No matches found" : nil
        }
    }

    public func downloadOpenSubtitle(_ hit: OsSubtitleHit) {
        let apiKey = appState.settings.openSubtitlesApiKey
        guard !apiKey.isEmpty else { return }
        let client = OpenSubtitlesClient(
            apiKey: apiKey,
            username: appState.settings.openSubtitlesUsername,
            password: appState.settings.openSubtitlesPassword,
            transport: appState.httpTransport
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let link = try await client.downloadSubtitle(fileId: hit.fileId)
                guard let url = URL(string: link) else { return }
                let resp = try await self.appState.httpTransport.get(url)
                let dir = self.appState.supportDirectory.appendingPathComponent("subtitles", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let dest = dir.appendingPathComponent("os_\(hit.fileId).srt")
                try resp.body.write(to: dest, options: .atomic)
                await self.loadSubtitleFile(
                    at: dest.path,
                    registerInDb: true,
                    origin: ExternalSubtitlesRepository.originOpenSubtitles
                )
            } catch {
                self.subtitleStatusMessage = "Download failed: \(error)"
            }
        }
    }

    // MARK: - Preview Thumbnails

    private func setupPreviewSource(
        for item: QueueItem,
        resolvedUrl: String?,
        throughCache: Bool,
        headers: [String: String]
    ) async {
        guard appState.settings.seekPreviewEnabled else {
            isRemoteDirectPreview = false
            await playbackPreview.attach(bif: nil, grabberFactory: nil)
            return
        }

        // 1. Local file: probe sibling Trickplay BIF off the main thread first.
        if let localPath = item.target.localPath, !localPath.isEmpty {
            isRemoteDirectPreview = false
            let log = appState.log
            let trickplay = await Task.detached(priority: .utility) {
                TrickplayPreview.find(mediaPath: localPath, log: log)
            }.value
            guard !Task.isCancelled, activeItemKey == item.key else { return }
            if let trickplay {
                await playbackPreview.attach(bif: trickplay.bif, grabberFactory: nil)
                return
            }
            await playbackPreview.attach(
                bif: nil,
                grabberFactory: {
                    try await FfmpegPreviewFrameGrabber.open(path: localPath, headers: [:])
                }
            )
            return
        }

        // 2. Remote stream: always route through local cache proxy when active to share 302/UA/blocks.
        let effectivePath = throughCache ? (resolvedUrl ?? "") : (resolvedUrl ?? item.target.url ?? "")
        guard !effectivePath.isEmpty else {
            isRemoteDirectPreview = false
            await playbackPreview.attach(bif: nil, grabberFactory: nil)
            return
        }
        isRemoteDirectPreview = !throughCache
        let grabHeaders = throughCache ? [:] : headers
        await playbackPreview.attach(
            bif: nil,
            grabberFactory: {
                try await FfmpegPreviewFrameGrabber.open(path: effectivePath, headers: grabHeaders)
            }
        )
    }

    public func requestSeekPreview(at seconds: Double?) {
        guard let seconds, appState.settings.seekPreviewEnabled else {
            seekPreviewImage = nil
            seekPreviewPositionSec = nil
            previewTask?.cancel()
            return
        }
        let now = nowProvider()
        // Protect uncached remote cloud drives from high-frequency Range request bursts.
        let minInterval = isRemoteDirectPreview ? 0.30 : 0.08
        guard now - lastPreviewRequestTime >= minInterval else { return }
        lastPreviewRequestTime = now
        seekPreviewPositionSec = seconds

        previewTask?.cancel()
        let posMs = Int((max(0, seconds) * 1000.0).rounded())
        previewTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            guard let thumb = await self.playbackPreview.frame(at: posMs), !Task.isCancelled else {
                return
            }
            switch thumb {
            case .image(_, let cgImage):
                self.seekPreviewImage = cgImage
            case .jpeg(_, let data):
                // Decode BIF JPEG off the main actor.
                let decoded = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                    return CGImageSourceCreateImageAtIndex(src, 0, nil)
                }.value
                guard !Task.isCancelled, let decoded else { return }
                self.seekPreviewImage = decoded
            case .loading:
                break
            }
        }
    }

    // MARK: - Segments

    private func loadSegmentsForCurrentItem(_ item: QueueItem, resolvedSource: JellyfinEmbySource? = nil) async {
        let introMode = appState.settings.introSkipMode
        let outroMode = appState.settings.outroSkipMode
        guard introMode != .never || outroMode != .never else { return }

        guard let sourceId = item.sourceId, let remoteId = item.remoteItemId else { return }
        let allowExternal = segmentModeWantsExternalLookup(introMode) || segmentModeWantsExternalLookup(outroMode)

        // Direct Emby/Jellyfin mediaSegments path (skips 404 & caches capability in Wave 1).
        let sourceTypeLower = item.sourceType?.lowercased()
        if sourceTypeLower == "emby" || sourceTypeLower == "jellyfin" {
            let source: JellyfinEmbySource?
            if let resolvedSource {
                source = resolvedSource
            } else {
                source = await resolveJellyfinEmbySource(sourceId: sourceId)
            }
            if let source,
               let serverSegs = try? await source.mediaSegments(itemId: remoteId),
               !serverSegs.isEmpty {
                guard !Task.isCancelled, activeItemKey == item.key else { return }
                let mapped = serverSegs.map(MediaSegment.init(serverSegment:))
                segmentResult = SegmentQueryResult(segments: mapped, externalLookedUp: false)
                return
            }
        }

        guard allowExternal || !(sourceTypeLower == "emby" || sourceTypeLower == "jellyfin") else { return }
        let isMovie = (item.entryKind?.lowercased() == "movie") || (item.seriesId == nil && item.seasonNumber == nil)
        let signature = "\(sourceId):\(remoteId)"
        let res = await appState.segmentLookup.lookup(
            signature: signature,
            sourceId: sourceId,
            remoteItemId: remoteId,
            isMovie: isMovie,
            season: item.seasonNumber,
            episode: item.episodeNumber,
            allowExternal: allowExternal
        )
        guard !Task.isCancelled, activeItemKey == item.key else { return }
        segmentResult = res
    }

    // MARK: - Danmaku

    private func dandanplayApiBase() -> String? {
        let first = appState.settings.danmakuApis
            .components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: ",")))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        return first
    }

    private func loadDanmakuForCurrentItem(_ item: QueueItem) async {
        guard appState.settings.danmakuEnabled else { return }
        if let (srcId, remoteKey) = trackMemoryKey(for: item),
           let saved = appState.danmakuSelections.forMedia(srcId, remoteKey) {
            danmakuSelection = saved
            danmakuOffsetMs = saved.offsetMs
            if saved.kind == .local, let path = saved.localPath, FileManager.default.fileExists(atPath: path) {
                await loadDanmakuXML(at: path, persist: false)
                return
            }
            if saved.kind == .episode, let episodeId = saved.episodeId {
                await fetchDanmakuComments(episodeId: episodeId, title: saved.title, persist: false)
                return
            }
        }

        // Auto match by filename via DandanplayClient.
        let fileName: String
        if let local = item.target.localPath {
            fileName = URL(fileURLWithPath: local).lastPathComponent
        } else {
            fileName = item.title
        }
        guard !fileName.isEmpty else { return }
        let client = DandanplayClient(apiBase: dandanplayApiBase(), transport: appState.httpTransport, log: appState.log)
        do {
            let matches = try await client.match(fileName: fileName)
            guard activeItemKey == item.key else { return }
            danmakuSearchMatches = matches
            if let top = matches.first {
                await fetchDanmakuComments(episodeId: top.episodeId, title: top.label, persist: true)
            }
        } catch {
            // Silently ignore auto-match network errors.
        }
    }

    public func searchDanmaku(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearchingDanmaku = true
        danmakuStatusMessage = nil
        let client = DandanplayClient(apiBase: dandanplayApiBase(), transport: appState.httpTransport, log: appState.log)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isSearchingDanmaku = false }
            do {
                let matches = try await client.match(fileName: trimmed)
                self.danmakuSearchMatches = matches
                if matches.isEmpty {
                    self.danmakuStatusMessage = "No danmaku matches"
                }
            } catch {
                self.danmakuStatusMessage = "Danmaku search failed"
            }
        }
    }

    public func selectDanmakuMatch(_ match: DanmakuMatch) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.fetchDanmakuComments(episodeId: match.episodeId, title: match.label, persist: true)
        }
    }

    public func fetchDanmakuComments(episodeId: Int, title: String, persist: Bool) async {
        let client = DandanplayClient(apiBase: dandanplayApiBase(), transport: appState.httpTransport, log: appState.log)
        do {
            let fetched = try await client.comments(episodeId: episodeId)
            danmakuComments = fetched
            rebuildDanmakuSession()
            danmakuStatusMessage = "\(fetched.count) comments loaded"
            if persist, let item = currentItem, let (srcId, remoteKey) = trackMemoryKey(for: item) {
                let selection = DanmakuSelection(
                    sourceId: srcId,
                    remoteKey: remoteKey,
                    kind: .episode,
                    title: title,
                    apiId: dandanplayApiBase() ?? DandanplayClient.defaultApiBase,
                    episodeId: episodeId,
                    offsetMs: danmakuOffsetMs
                )
                danmakuSelection = selection
                appState.danmakuSelections.save(selection)
            }
        } catch {
            danmakuStatusMessage = "Failed to load danmaku comments"
        }
    }

    public func importDanmakuXMLWithPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "Import Danmaku XML"
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.loadDanmakuXML(at: url.path, persist: true)
        }
    }

    public func loadDanmakuXML(at path: String, persist: Bool) async {
        do {
            // Stream raw UTF-8 bytes directly into XMLParser off the main actor (no Data->String->Data copy).
            let parsed = try await Task.detached(priority: .userInitiated) { () throws -> [DanmakuComment] in
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                return try DanmakuFileParser.parseThrowing(data: data)
            }.value
            guard !Task.isCancelled, !isTornDown else { return }
            danmakuComments = parsed
            rebuildDanmakuSession()
            danmakuStatusMessage = "Imported \(parsed.count) comments"
            if persist, let item = currentItem, let (srcId, remoteKey) = trackMemoryKey(for: item) {
                let selection = DanmakuSelection(
                    sourceId: srcId,
                    remoteKey: remoteKey,
                    kind: .local,
                    title: URL(fileURLWithPath: path).lastPathComponent,
                    localPath: path,
                    offsetMs: danmakuOffsetMs
                )
                danmakuSelection = selection
                appState.danmakuSelections.save(selection)
            }
        } catch {
            danmakuStatusMessage = "Failed to parse XML danmaku"
        }
    }

    public func adjustDanmakuOffset(byMs deltaMs: Int) {
        setDanmakuOffset(danmakuOffsetMs + deltaMs)
    }

    public func setDanmakuOffset(_ offsetMs: Int) {
        danmakuOffsetMs = max(-300_000, min(offsetMs, 300_000))
        rebuildDanmakuSession()
        if let item = currentItem, let (srcId, remoteKey) = trackMemoryKey(for: item) {
            appState.danmakuSelections.saveOffset(srcId, remoteKey, danmakuOffsetMs)
        }
    }

    public func rebuildDanmakuSession() {
        danmakuRebuildTask?.cancel()
        danmakuBuildVersion &+= 1
        var settings = appState.settings.danmakuSettings
        settings.offsetMs = danmakuOffsetMs
        let session = DanmakuSession(settings: settings, comments: danmakuComments)
        danmakuController.replaceSession(session, currentPositionMs: timeline.positionMs)
    }

    private func rebuildDanmakuSessionAsync(settings baseSettings: DanmakuSettings) {
        danmakuRebuildTask?.cancel()
        danmakuBuildVersion &+= 1
        let version = danmakuBuildVersion
        var settings = baseSettings
        settings.offsetMs = danmakuOffsetMs
        let comments = danmakuComments
        let posMs = timeline.positionMs

        danmakuRebuildTask = Task { @MainActor [weak self] in
            let session = await Task.detached(priority: .userInitiated) {
                DanmakuSession(settings: settings, comments: comments)
            }.value
            guard let self,
                  !Task.isCancelled,
                  !self.isTornDown,
                  self.danmakuBuildVersion == version else { return }
            self.danmakuController.replaceSession(session, currentPositionMs: posMs)
        }
    }

    // MARK: - Now Playing

    private func attachNowPlaying() {
        nowPlaying.attach(handlers: NowPlayingHandlers(
            onPlay: { [weak self] in
                Task { @MainActor [weak self] in self?.play() }
            },
            onPause: { [weak self] in
                Task { @MainActor [weak self] in self?.pause() }
            },
            onTogglePlayPause: { [weak self] in
                Task { @MainActor [weak self] in self?.togglePlayPause() }
            },
            onNext: { [weak self] in
                Task { @MainActor [weak self] in self?.playNextEpisode() }
            },
            onPrevious: { [weak self] in
                Task { @MainActor [weak self] in self?.playPreviousEpisode() }
            },
            onSeek: { [weak self] seconds in
                Task { @MainActor [weak self] in self?.seek(to: seconds) }
            }
        ))
    }

    private func pushNowPlaying(force: Bool) {
        guard let item = currentItem else { return }
        let isNowPlaying = isPlaying && !isPaused
        let stateChanged = item.title != lastNowPlayingTitle
            || isNowPlaying != lastNowPlayingPlaying
            || abs(speed - lastNowPlayingRate) > 0.001
            || abs(timeline.durationSec - lastNowPlayingDuration) > 0.5
        let now = nowProvider()
        // State-transition driven with 30s drift calibration (no 1Hz XPC churn).
        guard force || stateChanged || (now - lastNowPlayingPushTime >= 30.0) else { return }

        lastNowPlayingPushTime = now
        lastNowPlayingTitle = item.title
        lastNowPlayingPlaying = isNowPlaying
        lastNowPlayingRate = speed
        lastNowPlayingDuration = timeline.durationSec

        nowPlaying.update(NowPlayingMetadata(
            title: item.title,
            subtitle: displaySubtitleMeta,
            duration: timeline.durationSec,
            position: timeline.positionSec,
            rate: speed,
            isPlaying: isNowPlaying
        ))
    }

    // MARK: - Progress Reporting & Network Speed

    private func startProgressTimer() {
        progressTimerTask?.cancel()
        progressTimerTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, !self.isTornDown {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled, !self.isTornDown else { break }
                await self.flushProgress(isStopping: false)
            }
        }
    }

    public func flushProgress(isStopping: Bool) async {
        guard let item = currentItem else { return }
        let pos = timeline.positionSec
        saveLocalPosition(item: item, positionSec: pos)

        if let reporter = activeReporter {
            if isStopping {
                await reporter.stop(position: pos)
            } else {
                let dur = timeline.durationSec > 0 ? timeline.durationSec : nil
                await reporter.tick(position: pos, duration: dur, paused: isPaused)
            }
        }
        if isStopping {
            await drainPendingPositionWrites()
        }
    }

    private nonisolated static func enqueuePositionWrite(
        on queue: DispatchQueue,
        group: DispatchGroup,
        _ work: @escaping @Sendable () -> Void
    ) {
        group.enter()
        queue.async {
            defer { group.leave() }
            work()
        }
    }

    private nonisolated static func notifyPositionWritesDrained(
        on queue: DispatchQueue,
        group: DispatchGroup,
        completion: @escaping @Sendable () -> Void
    ) {
        group.notify(queue: queue) {
            completion()
        }
    }

    private func saveLocalPosition(item: QueueItem?, positionSec: Double) {
        guard let item, positionSec >= 1 else { return }
        let posMs = Int((positionSec * 1000.0).rounded())
        guard let entryId = localEntryId(for: item) else { return }
        let mediaRepo = appState.library.media
        Self.enqueuePositionWrite(on: positionSaveQueue, group: positionSaveGroup) {
            mediaRepo.recordPosition(entryId, posMs)
        }
    }

    private func drainPendingPositionWrites() async {
        let queue = positionSaveQueue
        let group = positionSaveGroup
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Self.notifyPositionWritesDrained(on: queue, group: group) {
                continuation.resume()
            }
        }
    }

    private func markLocalPlayedIfPossible(item: QueueItem) {
        guard let entryId = localEntryId(for: item) else { return }
        let mediaRepo = appState.library.media
        Self.enqueuePositionWrite(on: positionSaveQueue, group: positionSaveGroup) {
            mediaRepo.recordPlayed(entryId)
        }
    }

    private func localEntryId(for item: QueueItem) -> Int? {
        if item.key.hasPrefix("entry:"), let id = Int(item.key.dropFirst("entry:".count)) {
            return id
        }
        if let localPath = item.target.localPath,
           let srcStr = item.sourceId,
           let srcId = Int(srcStr) {
            return appState.library.media.versionFor(srcId, localPath)?.entryId
        }
        return nil
    }

    private func currentCachedFetchedBytes() -> Int64 {
        cachedFetchedBytesProvider?() ?? appState.playbackCache.fetchedBytes
    }

    private func anchorCacheSpeedBaseline() {
        lastSpeedSampleTime = nowProvider()
        lastSpeedSampleBytes = currentCachedFetchedBytes()
        hasSpeedSampleBaseline = true
    }

    private func setNetworkSpeedBytesPerSec(_ nextSpeed: Double) {
        if timeline.networkSpeedBytesPerSec != nextSpeed {
            timeline.networkSpeedBytesPerSec = nextSpeed
        }
        if showDetailsPanel && detailsSnapshot.cacheSpeedBytesPerSec != nextSpeed {
            detailsSnapshot.cacheSpeedBytesPerSec = nextSpeed
        }
    }

    private func syncBufferingSpeedTask() {
        let shouldRun = isBuffering
            && !isTornDown
            && isWindowVisible
            && isRemoteStream
            && (appState.settings.showNetworkSpeed || showDetailsPanel)
        guard shouldRun else {
            bufferingSpeedTask?.cancel()
            bufferingSpeedTask = nil
            return
        }
        guard bufferingSpeedTask == nil else { return }
        let intervalNs = bufferingSpeedSampleIntervalNs
        bufferingSpeedTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: intervalNs)
                } catch {
                    break
                }
                guard let self,
                      !Task.isCancelled,
                      !self.isTornDown,
                      self.isBuffering,
                      self.isWindowVisible,
                      self.isRemoteStream,
                      (self.appState.settings.showNetworkSpeed || self.showDetailsPanel) else {
                    break
                }
                self.updateNetworkSpeedSample()
            }
            if let self, !Task.isCancelled {
                self.bufferingSpeedTask = nil
            }
        }
    }

    func resetNetworkSpeedSampleWindow() {
        networkSpeed.clear()
        if !isTornDown && throughCache {
            anchorCacheSpeedBaseline()
        } else {
            lastSpeedSampleTime = 0
            lastSpeedSampleBytes = 0
            hasSpeedSampleBaseline = false
        }
        setNetworkSpeedBytesPerSec(0)
    }

    func updateNetworkSpeedSample(force: Bool = false) {
        guard isRemoteStream,
              appState.settings.showNetworkSpeed || showDetailsPanel else { return }
        let now = nowProvider()
        let isStaleWindow = hasSpeedSampleBaseline && now - lastSpeedSampleTime > 3.0

        if throughCache {
            guard !hasSpeedSampleBaseline || now - lastSpeedSampleTime >= 1.0 else { return }
            // O(1) atomic counter read — never recursively scans BlockStore directory.
            let currentBytes = currentCachedFetchedBytes()
            if isStaleWindow {
                networkSpeed.clear()
                lastSpeedSampleTime = now
                lastSpeedSampleBytes = currentBytes
                hasSpeedSampleBaseline = true
                setNetworkSpeedBytesPerSec(0)
                return
            }
            let elapsed = hasSpeedSampleBaseline ? max(0.001, now - lastSpeedSampleTime) : 1.0
            let hadBaseline = hasSpeedSampleBaseline
            lastSpeedSampleTime = now
            if hadBaseline && currentBytes >= lastSpeedSampleBytes {
                let delta = Double(currentBytes - lastSpeedSampleBytes)
                networkSpeed.add(delta / elapsed)
                setNetworkSpeedBytesPerSec(networkSpeed.bytesPerSecond)
            }
            lastSpeedSampleBytes = currentBytes
            hasSpeedSampleBaseline = true
            return
        }

        // Direct libmpv stream: avoid cross-C-lock property queries while chrome is hidden.
        guard topBarVisible || showDetailsPanel || isBuffering else { return }
        guard force || !hasSpeedSampleBaseline || now - lastSpeedSampleTime >= 1.0 else { return }

        guard let raw = engine?.getPropertyString("cache-speed"),
              let bytesPerSec = Double(raw),
              bytesPerSec.isFinite, bytesPerSec >= 0 else {
            if !force && isStaleWindow {
                networkSpeed.clear()
                lastSpeedSampleTime = now
                lastSpeedSampleBytes = 0
                hasSpeedSampleBaseline = true
                setNetworkSpeedBytesPerSec(0)
            }
            return
        }
        if isStaleWindow {
            networkSpeed.clear()
        }
        lastSpeedSampleTime = now
        hasSpeedSampleBaseline = true
        networkSpeed.add(bytesPerSec)
        setNetworkSpeedBytesPerSec(networkSpeed.bytesPerSecond)
    }
}
