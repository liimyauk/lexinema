import AppKit
import CoreGraphics
import Foundation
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

    public var isPlaying: Bool = false
    public var isPaused: Bool = true
    public var isBuffering: Bool = false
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

    // MARK: - Learning subtitles & dictionary state

    public var cues: [SubtitleCue] = []
    public var currentCueIndex: Int = -1
    public var translations: [Int: String] = [:]
    public var loopingCueIndex: Int?
    public var isLoadingSubtitles: Bool = false
    public var subtitleStatusMessage: String?

    public var hoverWord: HoverWordState?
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

    public var topBarVisible: Bool = true
    public var bottomBarVisible: Bool = true
    public private(set) var pointerInTopZone: Bool = false
    public private(set) var pointerInBottomZone: Bool = false
    public var activeDrawer: PlayerDrawerKind?
    public var activePopover: PlayerPopoverKind?
    public var showDetailsPanel: Bool = false
    public var osdMessage: PlayerOSDMessage?

    public var isFullscreen: Bool = false
    public var isPiP: Bool = false
    public var isPinned: Bool = false

    public var seekPreviewImage: CGImage?
    public var seekPreviewPositionSec: Double?

    // MARK: - Internal runtime bookkeeping

    @ObservationIgnored private var started = false
    @ObservationIgnored private var isTornDown = false
    @ObservationIgnored private var flusherToken: Bool = false
    @ObservationIgnored private var observedPlayToken: Int = -1
    @ObservationIgnored private var activeItemKey: String?
    @ObservationIgnored private var autoFittedItemKey: String?
    @ObservationIgnored private var autoFullscreenApplied: Bool = false
    @ObservationIgnored private var restoredTracksForItemKey: String?
    @ObservationIgnored private var preMuteVolume: Double = 100.0
    @ObservationIgnored private var activeReporter: PlaybackReporter?
    @ObservationIgnored private var networkSpeed = NetworkSpeed(windowSize: 5)
    @ObservationIgnored private var lastSpeedSampleTime: TimeInterval = 0
    @ObservationIgnored private var lastSpeedSampleBytes: Int = 0
    @ObservationIgnored private var speedSampleInFlight = false
    @ObservationIgnored private var isHoveringWord = false
    @ObservationIgnored private var isHoveringCard = false
    @ObservationIgnored private var lastDanmakuSettings: DanmakuSettings?

    @ObservationIgnored private var streamTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var mediaLoadTask: Task<Void, Never>?
    @ObservationIgnored private var hoverDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var hoverDismissTask: Task<Void, Never>?
    @ObservationIgnored private var topHideTask: Task<Void, Never>?
    @ObservationIgnored private var bottomHideTask: Task<Void, Never>?
    @ObservationIgnored private var osdHideTask: Task<Void, Never>?
    @ObservationIgnored private var progressTimerTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var lastPreviewRequestTime: TimeInterval = 0
    @ObservationIgnored private var lastNowPlayingPushTime: TimeInterval = 0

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
        pauseCallbackOverride: (@MainActor () -> Void)? = nil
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
        appState.settings.learningMode && !cues.isEmpty
    }

    public var isLoopingCurrentSentence: Bool {
        loopingCueIndex != nil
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
        let cacheDir = appState.supportDirectory.appendingPathComponent(PlaybackCache.directoryName).path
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

        cancelRuntimeActivities()
        keyboardMonitor.stop()
        nowPlaying.detach()
        appState.windowHost.setPlayerFullscreenListener(nil)
        if flusherToken {
            appState.playbackQueue.activePlaybackFlusher = nil
            flusherToken = false
        }

        await flushProgress(isStopping: true)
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

        cancelRuntimeActivities()
        keyboardMonitor.stop()
        nowPlaying.detach()
        appState.windowHost.setPlayerFullscreenListener(nil)
        if flusherToken {
            appState.playbackQueue.activePlaybackFlusher = nil
            flusherToken = false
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
        mediaLoadTask?.cancel()
        mediaLoadTask = nil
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
                if updated != self.lastDanmakuSettings {
                    self.lastDanmakuSettings = updated
                    self.rebuildDanmakuSession()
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

        mediaLoadTask?.cancel()
        activeItemKey = item.key
        autoFittedItemKey = nil
        restoredTracksForItemKey = nil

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
        networkSpeed.clear()
        lastSpeedSampleTime = 0
        lastSpeedSampleBytes = 0
        errorMessage = nil
        isEOF = false

        detailsSnapshot = PlaybackDetailsSnapshot(
            protocolName: PlaybackDetailsSnapshot.protocolOf(item),
            fileExtension: PlaybackDetailsSnapshot.extensionOf(item.target),
            throughCache: false,
            isRemote: item.target.url != nil,
            fileSizeBytes: PlaybackDetailsSnapshot.localFileSize(item.target)
        )

        let policy = MpvCachePolicy(mode: appState.settings.cacheMode, learningMode: appState.settings.learningMode)
        appState.playbackCache.policy = policy

        let resolvedTarget: (url: String, throughCache: Bool) = {
            if item.target.url != nil, appState.settings.cacheMode != .off {
                return appState.playbackCache.openMpv(item.target)
            }
            return (url: item.target.url ?? item.target.localPath ?? "", throughCache: false)
        }()
        throughCache = resolvedTarget.throughCache
        detailsSnapshot.throughCache = throughCache

        if !resolvedTarget.url.isEmpty {
            applyCachePolicyToEngine()
            engine?.setVolume(effectiveVolume)
            engine?.setSpeed(speed)
            engine?.open(
                url: resolvedTarget.url,
                headers: throughCache ? [:] : item.target.headers,
                startSeconds: item.startPosition,
                autoPlay: true
            )
            isPlaying = true
            isPaused = false
        }

        // Start remote reporter when applicable.
        if let sourceId = item.sourceId,
           let remoteId = item.remoteItemId {
            let resume = item.startPosition
            Task { @MainActor [weak self] in
                guard let self,
                      let server = await self.appState.mediaServers.source(for: sourceId) as? JellyfinEmbySource,
                      self.activeItemKey == item.key else { return }
                let reporter = PlaybackReporter(gateway: server, itemId: remoteId)
                self.activeReporter = reporter
                await reporter.start(resumeAt: resume)
            }
        } else {
            activeReporter = nil
        }

        pushNowPlaying(force: true)

        mediaLoadTask = Task { @MainActor [weak self] in
            guard let self, !self.isTornDown else { return }
            await self.setupPreviewSource(for: item)
            guard !Task.isCancelled else { return }
            await self.loadSubtitlesForCurrentItem(item)
            guard !Task.isCancelled else { return }
            await self.loadSegmentsForCurrentItem(item)
            guard !Task.isCancelled else { return }
            await self.loadDanmakuForCurrentItem(item)
        }
    }

    private func applyCachePolicyToEngine() {
        let policy = MpvCachePolicy(mode: appState.settings.cacheMode, learningMode: appState.settings.learningMode)
        appState.playbackCache.policy = policy
        let isRemote = currentItem?.target.url != nil
        if let engine {
            let shouldCache = policy.shouldCache(isRemote: isRemote)
            _ = engine.setProperty("cache-on-disk", shouldCache ? "yes" : "no")
        }
    }

    // MARK: - High-frequency tick & Snapshot handling

    private func handlePositionUpdate(position: TimeInterval, buffered: TimeInterval) {
        timeline.positionSec = position
        timeline.bufferedSec = max(buffered, position)

        let posMs = Int((max(0, position) * 1000.0).rounded())

        // Danmaku incremental advancement (zero layout overhead).
        if appState.settings.danmakuEnabled {
            danmakuController.advance(to: posMs)
        }

        // Network speed estimation for remote streams.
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

        // Remote reporter tick (internally throttled to 10s).
        if let reporter = activeReporter {
            let dur = timeline.durationSec > 0 ? timeline.durationSec : nil
            let paused = isPaused
            Task {
                await reporter.tick(position: position, duration: dur, paused: paused)
            }
        }

        pushNowPlaying(force: false)
    }

    private func handleSnapshot(_ snap: MPVPlaybackSnapshot) {
        let pauseChanged = snap.isPaused != isPaused
        isPlaying = snap.isPlaying
        isPaused = snap.isPaused
        isBuffering = snap.isBuffering
        isEOF = snap.isEOF
        if snap.duration > 0 {
            timeline.durationSec = snap.duration
        }
        speed = snap.speed > 0 ? snap.speed : speed
        if let recovered = VolumeModel.baseVolumeFromMpv(
            mpvVolume: snap.volume,
            boostPercent: volumeBoostPercent,
            muted: isMuted
        ) {
            baseVolume = recovered
        }
        if let err = snap.errorMessage, !err.isEmpty {
            errorMessage = err
        }

        audioTracks = SubtitlePreference.realAudioTracks(from: snap.tracks)
        subtitleTracks = SubtitlePreference.realSubtitleTracks(from: snap.tracks)
        selectedAudioTrackId = snap.audioTrackId
        selectedSubtitleTrackId = snap.subtitleTrackId
        chapters = snap.chapters
        videoParams = snap.videoParams
        audioParams = snap.audioParams

        // Refresh inspector details snapshot.
        detailsSnapshot.durationSec = snap.duration
        detailsSnapshot.width = snap.videoParams.width
        detailsSnapshot.height = snap.videoParams.height
        detailsSnapshot.fps = snap.estimatedFps
        detailsSnapshot.videoBitrate = snap.videoBitrate
        detailsSnapshot.audioBitrate = snap.audioBitrate
        detailsSnapshot.pixelFormat = snap.videoParams.pixelFormat
        detailsSnapshot.hwPixelFormat = snap.videoParams.hwPixelFormat
        detailsSnapshot.hwdecCurrent = snap.hwdecCurrent
        detailsSnapshot.gamma = snap.videoParams.gamma
        detailsSnapshot.primaries = snap.videoParams.primaries
        detailsSnapshot.colormatrix = snap.videoParams.colormatrix
        detailsSnapshot.sigPeak = snap.videoParams.sigPeak
        detailsSnapshot.colorLevels = snap.videoParams.colorlevels
        detailsSnapshot.audioChannels = snap.audioParams.hrChannels
        detailsSnapshot.audioChannelCount = snap.audioParams.channelCount
        detailsSnapshot.audioSampleRate = snap.audioParams.sampleRate
        detailsSnapshot.cacheDurationSec = max(0, timeline.bufferedSec - timeline.positionSec)
        detailsSnapshot.cacheSpeedBytesPerSec = timeline.networkSpeedBytesPerSec
        if let activeAudio = audioTracks.first(where: { $0.id == snap.audioTrackId }) {
            detailsSnapshot.audioCodec = activeAudio.codec ?? ""
        }
        if let activeVideo = snap.videoTracks.first {
            detailsSnapshot.videoCodec = activeVideo.codec ?? ""
        }

        if let item = currentItem {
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
                Task {
                    await reporter.tick(position: pos, duration: dur, paused: snap.isPaused)
                }
            }
            pushNowPlaying(force: true)
        }
    }

    private func handleEndFile(_ event: MPVEndFileEvent) {
        if event.reason == .error {
            errorMessage = event.errorMessage ?? "Playback error"
            return
        }
        guard event.reason == .eof else { return }

        if let item = currentItem {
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
        let clamped = max(0, timeline.durationSec > 0 ? min(seconds, timeline.durationSec) : seconds)
        timeline.positionSec = clamped
        timeline.scrubbingPositionSec = nil
        engine?.seek(to: clamped, exact: exact)
        danmakuController.rebuildWindow(at: Int((clamped * 1000.0).rounded()))
        if !cues.isEmpty {
            currentCueIndex = SentenceNavigation.sentenceIndex(at: clamped, in: cues)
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

        if appState.settings.autoHideControls {
            if inTopZone {
                topBarVisible = true
            }
            if inBottomZone {
                bottomBarVisible = true
            }
        } else {
            topBarVisible = true
            bottomBarVisible = true
        }
        scheduleControlsAutoHide()
    }

    public func onPointerExitedWindow() {
        pointerInTopZone = false
        pointerInBottomZone = false
        scheduleControlsAutoHide()
    }

    public func revealBothBars() {
        topBarVisible = true
        bottomBarVisible = true
        scheduleControlsAutoHide()
    }

    private func scheduleControlsAutoHide() {
        topHideTask?.cancel()
        topHideTask = nil
        bottomHideTask?.cancel()
        bottomHideTask = nil

        let mustStayVisible = isPaused
            || activeDrawer != nil
            || activePopover != nil
            || showDetailsPanel
            || hoverWord != nil
            || dictionarySheetPresented
        guard !mustStayVisible else {
            topBarVisible = true
            bottomBarVisible = true
            return
        }

        let delay = controlsHideNs
        if topBarVisible && !pointerInTopZone {
            topHideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delay)
                guard let self, !Task.isCancelled,
                      !self.pointerInTopZone,
                      !self.isPaused,
                      self.activeDrawer == nil,
                      self.activePopover == nil,
                      !self.showDetailsPanel,
                      self.hoverWord == nil,
                      !self.dictionarySheetPresented else { return }
                self.topBarVisible = false
            }
        }
        if bottomBarVisible && !pointerInBottomZone {
            bottomHideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delay)
                guard let self, !Task.isCancelled,
                      !self.pointerInBottomZone,
                      !self.isPaused,
                      self.activeDrawer == nil,
                      self.activePopover == nil,
                      !self.showDetailsPanel,
                      self.hoverWord == nil,
                      !self.dictionarySheetPresented else { return }
                self.bottomBarVisible = false
            }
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

    public func syncSubtitleRenderingMode() {
        guard let engine else { return }
        if shouldRenderLearningOverlay {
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
        _ = engine.setProperty("sub-ass-override", rawAssOverride ? "no" : "force")
        _ = engine.setProperty("sub-ass", rawAssOverride ? "yes" : "no")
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

        if let (srcId, remoteKey) = trackMemoryKey(for: item) {
            let saved = appState.trackSelections.get(srcId, remoteKey)
            if let audioOrd = saved.audioOrdinal, realAudio.indices.contains(audioOrd) {
                engine?.selectAudioTrack(id: realAudio[audioOrd].id)
            }
            if saved.subtitleRemembered {
                if let extPath = saved.subtitlePath, !extPath.isEmpty {
                    engine?.addExternalSubtitle(path: extPath, select: true)
                    return
                }
                if let subOrd = saved.subtitleOrdinal, realSubs.indices.contains(subOrd) {
                    engine?.selectSubtitleTrack(id: realSubs[subOrd].id)
                    return
                } else {
                    engine?.selectSubtitleTrack(id: nil)
                    return
                }
            }
        }

        if appState.settings.autoSelectTrack {
            let preferred = SubtitleLanguage.fromWire(appState.settings.preferredSubtitleLanguages)
            if let choice = SubtitlePreference.pickSubtitleTrack(tracks: realSubs, preferred: preferred) {
                engine?.selectSubtitleTrack(id: choice.track.id)
            }
        }
    }

    private func trackMemoryKey(for item: QueueItem) -> (Int, String)? {
        guard let srcStr = item.sourceId, let srcId = Int(srcStr) else { return nil }
        let remoteKey = item.remoteItemId ?? item.target.localPath ?? item.target.url ?? item.key
        return (srcId, remoteKey)
    }

    // MARK: - Learning Subtitle Loading & Translation

    private func loadSubtitlesForCurrentItem(_ item: QueueItem) async {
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
                guard activeItemKey == item.key else { return }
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
                subtitleStatusMessage = "No subtitle cues found"
                return
            }
            cues = parsed
            translations = [:]
            currentCueIndex = SentenceNavigation.sentenceIndex(at: timeline.positionSec, in: parsed)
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

    private func setupPreviewSource(for item: QueueItem) async {
        guard appState.settings.seekPreviewEnabled else {
            await playbackPreview.attach(bif: nil, grabberFactory: nil)
            return
        }
        let targetPath = item.target.localPath ?? item.target.url
        guard let targetPath, !targetPath.isEmpty else {
            await playbackPreview.attach(bif: nil, grabberFactory: nil)
            return
        }
        let headers = item.target.headers
        await playbackPreview.attach(
            bif: nil,
            grabberFactory: {
                try await FfmpegPreviewFrameGrabber.open(path: targetPath, headers: headers)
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
        guard now - lastPreviewRequestTime >= 0.08 else { return }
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
                if let nsImage = NSImage(data: data),
                   let cg = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    self.seekPreviewImage = cg
                }
            case .loading:
                break
            }
        }
    }

    // MARK: - Segments

    private func loadSegmentsForCurrentItem(_ item: QueueItem) async {
        let introMode = appState.settings.introSkipMode
        let outroMode = appState.settings.outroSkipMode
        guard introMode != .never || outroMode != .never else { return }

        guard let sourceId = item.sourceId, let remoteId = item.remoteItemId else { return }
        let allowExternal = segmentModeWantsExternalLookup(introMode) || segmentModeWantsExternalLookup(outroMode)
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
        guard activeItemKey == item.key else { return }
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
            let xml = try TextEncodingService.readTextFile(at: path)
            let parsed = try DanmakuFileParser().parse(xml)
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
        var settings = appState.settings.danmakuSettings
        settings.offsetMs = danmakuOffsetMs
        let session = DanmakuSession(settings: settings, comments: danmakuComments)
        danmakuController.replaceSession(session, currentPositionMs: timeline.positionMs)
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
        let now = nowProvider()
        if !force && now - lastNowPlayingPushTime < 1.0 { return }
        lastNowPlayingPushTime = now
        guard let item = currentItem else { return }
        nowPlaying.update(NowPlayingMetadata(
            title: item.title,
            subtitle: displaySubtitleMeta,
            duration: timeline.durationSec,
            position: timeline.positionSec,
            rate: speed,
            isPlaying: isPlaying && !isPaused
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
    }

    private func saveLocalPosition(item: QueueItem?, positionSec: Double) {
        guard let item, positionSec >= 1 else { return }
        let posMs = Int((positionSec * 1000.0).rounded())
        guard let entryId = localEntryId(for: item) else { return }
        appState.library.media.recordPosition(entryId, posMs)
    }

    private func markLocalPlayedIfPossible(item: QueueItem) {
        guard let entryId = localEntryId(for: item) else { return }
        appState.library.media.recordPlayed(entryId)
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

    private func updateNetworkSpeedSample() {
        guard currentItem?.target.url != nil,
              appState.settings.showNetworkSpeed,
              !speedSampleInFlight else { return }
        let now = nowProvider()
        guard now - lastSpeedSampleTime >= 1.0 else { return }
        let elapsed = max(0.001, now - lastSpeedSampleTime)
        lastSpeedSampleTime = now

        guard let store = appState.playbackCache.store else { return }
        speedSampleInFlight = true
        Task { @MainActor [weak self] in
            let currentBytes = await store.totalBytes()
            guard let self, !self.isTornDown else { return }
            self.speedSampleInFlight = false
            if self.lastSpeedSampleBytes > 0 && currentBytes >= self.lastSpeedSampleBytes {
                let delta = Double(currentBytes - self.lastSpeedSampleBytes)
                self.networkSpeed.add(delta / elapsed)
                self.timeline.networkSpeedBytesPerSec = self.networkSpeed.bytesPerSecond
            }
            self.lastSpeedSampleBytes = currentBytes
        }
    }
}
