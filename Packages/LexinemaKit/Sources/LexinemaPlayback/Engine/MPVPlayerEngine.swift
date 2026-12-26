import CLibMPV
import Foundation
import LexinemaCore

/// Track classification reported by libmpv `track-list`.
public enum MPVTrackKind: String, Sendable, Equatable, Hashable {
    case video
    case audio
    case subtitle
}

/// One media track reported by libmpv's `track-list` property.
public struct MPVTrack: Sendable, Equatable, Hashable, Identifiable {
    public let id: Int
    public let kind: MPVTrackKind
    public let title: String?
    public let lang: String?
    public let codec: String?
    public let isDefault: Bool
    public let isForced: Bool
    public let isExternal: Bool
    public let isSelected: Bool
    public let externalFilename: String?

    public init(
        id: Int,
        kind: MPVTrackKind,
        title: String? = nil,
        lang: String? = nil,
        codec: String? = nil,
        isDefault: Bool = false,
        isForced: Bool = false,
        isExternal: Bool = false,
        isSelected: Bool = false,
        externalFilename: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.lang = lang
        self.codec = codec
        self.isDefault = isDefault
        self.isForced = isForced
        self.isExternal = isExternal
        self.isSelected = isSelected
        self.externalFilename = externalFilename
    }
}

/// Video stream parameters from libmpv's `video-params` property.
public struct MPVVideoParams: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let displayWidth: Int
    public let displayHeight: Int
    public let par: Double
    public let pixelFormat: String
    public let hwPixelFormat: String
    public let colormatrix: String
    public let colorlevels: String
    public let primaries: String
    public let gamma: String
    public let sigPeak: Double

    public init(
        width: Int = 0,
        height: Int = 0,
        displayWidth: Int = 0,
        displayHeight: Int = 0,
        par: Double = 0,
        pixelFormat: String = "",
        hwPixelFormat: String = "",
        colormatrix: String = "",
        colorlevels: String = "",
        primaries: String = "",
        gamma: String = "",
        sigPeak: Double = 0
    ) {
        self.width = width
        self.height = height
        self.displayWidth = displayWidth
        self.displayHeight = displayHeight
        self.par = par
        self.pixelFormat = pixelFormat
        self.hwPixelFormat = hwPixelFormat
        self.colormatrix = colormatrix
        self.colorlevels = colorlevels
        self.primaries = primaries
        self.gamma = gamma
        self.sigPeak = sigPeak
    }

    public var displayAspectRatio: Double {
        if displayWidth > 0 && displayHeight > 0 {
            return Double(displayWidth) / Double(displayHeight)
        }
        guard width > 0 && height > 0 else { return 0 }
        let ratio = par > 0 ? par : 1.0
        return (Double(width) * ratio) / Double(height)
    }
}

/// Audio stream parameters from libmpv's `audio-params` property.
public struct MPVAudioParams: Sendable, Equatable {
    public let sampleRate: Int
    public let channelCount: Int
    public let hrChannels: String
    public let format: String

    public init(
        sampleRate: Int = 0,
        channelCount: Int = 0,
        hrChannels: String = "",
        format: String = ""
    ) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.hrChannels = hrChannels
        self.format = format
    }
}

/// High-frequency position update, decoupled from `MPVPlaybackSnapshot`.
public struct MPVPositionUpdate: Sendable, Equatable {
    public let position: TimeInterval
    public let bufferedPosition: TimeInterval

    public init(position: TimeInterval, bufferedPosition: TimeInterval) {
        self.position = position
        self.bufferedPosition = bufferedPosition
    }
}

/// End-of-file event reason reported by `MPV_EVENT_END_FILE`.
public enum MPVEndFileReason: Int32, Sendable, Equatable {
    case eof = 0
    case stop = 2
    case quit = 3
    case error = 4
    case redirect = 5
    case unknown = -1

    init(mpvReason: mpv_end_file_reason) {
        switch mpvReason {
        case MPV_END_FILE_REASON_EOF: self = .eof
        case MPV_END_FILE_REASON_STOP: self = .stop
        case MPV_END_FILE_REASON_QUIT: self = .quit
        case MPV_END_FILE_REASON_ERROR: self = .error
        case MPV_END_FILE_REASON_REDIRECT: self = .redirect
        default: self = .unknown
        }
    }
}

/// Payload emitted for `MPV_EVENT_END_FILE`.
public struct MPVEndFileEvent: Sendable, Equatable {
    public let reason: MPVEndFileReason
    public let errorCode: Int32
    public let errorMessage: String?

    public init(reason: MPVEndFileReason, errorCode: Int32 = 0, errorMessage: String? = nil) {
        self.reason = reason
        self.errorCode = errorCode
        self.errorMessage = errorMessage
    }
}

/// Low-frequency playback state snapshot (excludes high-frequency `time-pos`).
public struct MPVPlaybackSnapshot: Sendable, Equatable {
    public var isPlaying: Bool
    public var isPaused: Bool
    public var isBuffering: Bool
    public var isEOF: Bool
    public var duration: TimeInterval
    public var speed: Double
    public var volume: Double
    public var audioTrackId: Int?
    public var subtitleTrackId: Int?
    public var tracks: [MPVTrack]
    public var chapters: [MpvChapter]
    public var videoParams: MPVVideoParams
    public var audioParams: MPVAudioParams
    public var videoBitrate: Int
    public var audioBitrate: Int
    public var estimatedFps: Double
    public var hwdecCurrent: String
    public var subText: String
    public var errorMessage: String?
    /// Audio output driver libmpv currently has open (e.g. `"coreaudio"`), pushed by the
    /// `current-ao` property observer. `nil` until the driver finishes initializing.
    public var currentAudioOutput: String?

    public init(
        isPlaying: Bool = false,
        isPaused: Bool = true,
        isBuffering: Bool = false,
        isEOF: Bool = false,
        duration: TimeInterval = 0,
        speed: Double = 1.0,
        volume: Double = 100.0,
        audioTrackId: Int? = nil,
        subtitleTrackId: Int? = nil,
        tracks: [MPVTrack] = [],
        chapters: [MpvChapter] = [],
        videoParams: MPVVideoParams = MPVVideoParams(),
        audioParams: MPVAudioParams = MPVAudioParams(),
        videoBitrate: Int = 0,
        audioBitrate: Int = 0,
        estimatedFps: Double = 0,
        hwdecCurrent: String = "",
        subText: String = "",
        errorMessage: String? = nil,
        currentAudioOutput: String? = nil
    ) {
        self.isPlaying = isPlaying
        self.isPaused = isPaused
        self.isBuffering = isBuffering
        self.isEOF = isEOF
        self.duration = duration
        self.speed = speed
        self.volume = volume
        self.audioTrackId = audioTrackId
        self.subtitleTrackId = subtitleTrackId
        self.tracks = tracks
        self.chapters = chapters
        self.videoParams = videoParams
        self.audioParams = audioParams
        self.videoBitrate = videoBitrate
        self.audioBitrate = audioBitrate
        self.estimatedFps = estimatedFps
        self.hwdecCurrent = hwdecCurrent
        self.subText = subText
        self.errorMessage = errorMessage
        self.currentAudioOutput = currentAudioOutput
    }

    public var audioTracks: [MPVTrack] { tracks.filter { $0.kind == .audio } }
    public var subtitleTracks: [MPVTrack] { tracks.filter { $0.kind == .subtitle } }
    public var videoTracks: [MPVTrack] { tracks.filter { $0.kind == .video } }
}

/// Errors thrown by `MPVPlayerEngine` initialization or render context creation.
public enum MPVPlayerError: Error, Sendable, CustomStringConvertible {
    case createFailed
    case initializeFailed(code: Int32, message: String)
    case renderContextFailed(code: Int32, message: String)
    case alreadyShutDown

    public var description: String {
        switch self {
        case .createFailed:
            return "mpv_create() returned NULL"
        case .initializeFailed(let code, let message):
            return "mpv_initialize() failed (\(code)): \(message)"
        case .renderContextFailed(let code, let message):
            return "mpv_render_context_create() failed (\(code)): \(message)"
        case .alreadyShutDown:
            return "MPVPlayerEngine has been shut down"
        }
    }
}

/// Thread-safe Swift wrapper around `CLibMPV` (`mpv_handle`).
///
/// Design notes:
/// - A dedicated background `Thread` drains `mpv_wait_event(-1)` so the main thread is never blocked.
/// - Control calls synchronize access to the `OpaquePointer` via `lock` and never hold `lock` across
///   blocking waits (`mpv_wait_event`, `mpv_terminate_destroy`, `mpv_render_context_free`).
/// - High-frequency position updates (`position` / `bufferedPosition`) are emitted on a separate
///   throttled channel from low-frequency `MPVPlaybackSnapshot` updates.
/// - Shutdown strictly frees any attached `mpv_render_context` (invoking the layer's teardown hook
///   when registered) before calling `mpv_terminate_destroy`.
public final class MPVPlayerEngine: @unchecked Sendable {
    public static let subsystem = "lexinema.playback.mpv"

    /// Property observation reply tags.
    private enum ReplyID: UInt64 {
        case timePos = 1
        case duration = 2
        case demuxerCacheTime = 3
        case pause = 4
        case pausedForCache = 5
        case eofReached = 6
        case volume = 7
        case speed = 8
        case trackList = 9
        case chapterList = 10
        case videoParams = 11
        case audioParams = 12
        case audioBitrate = 13
        case videoBitrate = 14
        case estimatedFps = 15
        case hwdecCurrent = 16
        case subText = 17
        case aid = 18
        case sid = 19
        case currentAO = 20
    }

    public let configuration: MpvConfiguration
    public let logBridge: MpvLogBridge

    private let lock = NSCondition()
    private let controlQueue = DispatchQueue(label: "lexinema.playback.mpv.control")
    private let positionThrottleInterval: TimeInterval

    private var handle: OpaquePointer?
    private var inFlightHandleCalls = 0
    private var renderContext: OpaquePointer?
    private var renderContextTeardown: (@Sendable () -> Void)?
    private var isShuttingDown = false
    private var isShutdownComplete = false
    private var eventThread: Thread?
    private let eventLoopExited = DispatchSemaphore(value: 0)
    private var hasEventLoop = false

    private var _snapshot = MPVPlaybackSnapshot()
    private var _position: TimeInterval = 0
    private var _bufferedPosition: TimeInterval = 0
    private var _lastPositionEmitTime: TimeInterval = 0
    private var _hasLoadedMedia = false
    /// True only between `MPV_EVENT_FILE_LOADED` and the next `END_FILE`/`open`/`stop`.
    /// `sub-add` issued before the file finishes loading is silently dropped by libmpv, so
    /// external subtitles arriving early are held here until `FILE_LOADED` (protected by `lock`).
    private var _fileLoaded = false
    private var pendingExternalSubtitles: [(path: String, select: Bool)] = []
    private var _diagnosticsObserved = false

    private var positionContinuations: [UUID: AsyncStream<MPVPositionUpdate>.Continuation] = [:]
    private var snapshotContinuations: [UUID: AsyncStream<MPVPlaybackSnapshot>.Continuation] = [:]
    private var logContinuations: [UUID: AsyncStream<MPVLogEvent>.Continuation] = [:]
    private var endFileContinuations: [UUID: AsyncStream<MPVEndFileEvent>.Continuation] = [:]

    /// Optional direct callbacks for low-overhead observers.
    public var onPosition: (@Sendable (MPVPositionUpdate) -> Void)? {
        get { lock.withLock { _onPosition } }
        set { lock.withLock { _onPosition = newValue } }
    }
    public var onSnapshot: (@Sendable (MPVPlaybackSnapshot) -> Void)? {
        get { lock.withLock { _onSnapshot } }
        set { lock.withLock { _onSnapshot = newValue } }
    }
    public var onLog: (@Sendable (MPVLogEvent) -> Void)? {
        get { lock.withLock { _onLog } }
        set { lock.withLock { _onLog = newValue } }
    }
    public var onEndFile: (@Sendable (MPVEndFileEvent) -> Void)? {
        get { lock.withLock { _onEndFile } }
        set { lock.withLock { _onEndFile = newValue } }
    }

    private var _onPosition: (@Sendable (MPVPositionUpdate) -> Void)?
    private var _onSnapshot: (@Sendable (MPVPlaybackSnapshot) -> Void)?
    private var _onLog: (@Sendable (MPVLogEvent) -> Void)?
    private var _onEndFile: (@Sendable (MPVEndFileEvent) -> Void)?

    public var snapshot: MPVPlaybackSnapshot {
        lock.withLock { _snapshot }
    }

    public var position: TimeInterval {
        lock.withLock { _position }
    }

    public var bufferedPosition: TimeInterval {
        lock.withLock { _bufferedPosition }
    }

    public var isActive: Bool {
        lock.withLock { handle != nil && !isShuttingDown }
    }

    public var hasRenderContext: Bool {
        lock.withLock { renderContext != nil }
    }

    /// Creates and initializes a libmpv instance.
    ///
    /// - Parameters:
    ///   - configuration: Contract & HDR configuration.
    ///   - log: Optional `AppLog` for forwarding libmpv messages.
    ///   - vo: Video output (`"libmpv"` for `MPVVideoLayer`; tests may pass `"null"`).
    ///   - ao: Audio output driver list. Empty (`""`) leaves `--ao` unset so libmpv probes the
    ///     system default (coreaudio on macOS). There is no `"auto"` audio driver in libmpv —
    ///     passing it makes audio initialization fail with `Audio output auto not found!`;
    ///     `"auto"` is therefore treated as "unset" here. Tests may pass `"null"`.
    ///   - hwdec: Hardware decoding mode (`"auto-safe"` enables VideoToolbox on macOS).
    ///   - logLevel: `mpv_request_log_messages` level string (default `"warn"`).
    ///   - positionThrottleInterval: Minimum interval between throttled position updates.
    public init(
        configuration: MpvConfiguration = MpvConfiguration(),
        log: AppLog? = nil,
        vo: String = "libmpv",
        ao: String = "",
        hwdec: String = "auto-safe",
        logLevel: String = "warn",
        positionThrottleInterval: TimeInterval = 0.1
    ) throws {
        self.configuration = configuration
        self.logBridge = MpvLogBridge(subsystem: Self.subsystem, log: log)
        self.positionThrottleInterval = max(0, positionThrottleInterval)

        guard let h = mpv_create() else {
            throw MPVPlayerError.createFailed
        }

        // Core initialization options before mpv_initialize().
        _ = mpv_set_option_string(h, "vo", vo)
        // `--ao` accepts a driver list only; "auto" is not a driver name and leaves libmpv
        // unable to open any audio device, so only explicit driver names are forwarded.
        let trimmedAO = ao.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedAO.isEmpty, trimmedAO.lowercased() != "auto" {
            _ = mpv_set_option_string(h, "ao", trimmedAO)
        }
        _ = mpv_set_option_string(h, "hwdec", hwdec)
        _ = mpv_set_option_string(h, "sub-ass", "no")
        _ = mpv_set_option_string(h, "sub-visibility", "no")
        _ = mpv_set_option_string(h, "sub-auto", "fuzzy")
        _ = mpv_set_option_string(h, "sub-delay", "0")
        _ = mpv_set_option_string(h, "keep-open", "yes")
        _ = mpv_set_option_string(h, "idle", "yes")
        _ = mpv_set_option_string(h, "cache-on-disk", "yes")
        _ = mpv_set_option_string(h, "audio-display", "no")
        _ = mpv_set_option_string(h, "audio-channels", "auto")
        _ = mpv_set_option_string(h, "audio-device", "auto")
        _ = mpv_set_option_string(h, "network-timeout", "20")
        _ = mpv_set_option_string(
            h,
            "stream-lavf-o",
            "reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_on_http_error=429,500,502,503,504,reconnect_delay_max=5"
        )
        _ = mpv_set_option_string(h, "loop", "no")
        _ = mpv_set_option_string(h, "pause", "yes")
        _ = mpv_set_option_string(h, "osd-level", "0")
        _ = mpv_set_option_string(h, "load-scripts", "no")
        _ = mpv_set_option_string(h, "terminal", "no")
        _ = mpv_set_option_string(h, "input-default-bindings", "no")
        _ = mpv_set_option_string(h, "input-vo-keyboard", "no")
        _ = mpv_set_option_string(h, "title", "Lexinema")

        if let cacheDir = configuration.cacheDirectory, !cacheDir.isEmpty {
            _ = mpv_set_option_string(h, "cache-dir", cacheDir)
        }

        let initRC = mpv_initialize(h)
        guard initRC >= 0 else {
            let msg = Self.errorString(initRC)
            mpv_terminate_destroy(h)
            throw MPVPlayerError.initializeFailed(code: initRC, message: msg)
        }

        self.handle = h

        // Apply contract runtime properties + HDR / Dolby Vision properties.
        configuration.apply(to: h)

        // Forward libmpv logs through MpvLogBridge.
        _ = mpv_request_log_messages(h, logLevel)

        // Register all observed properties.
        Self.observeProperties(on: h)

        // Start dedicated background event loop.
        self.hasEventLoop = true
        let thread = Thread { [weak self] in
            self?.runEventLoop()
        }
        thread.name = "lexinema.playback.mpv.events"
        thread.qualityOfService = .userInitiated
        self.eventThread = thread
        thread.start()
    }

    deinit {
        shutdown()
    }

    // MARK: - AsyncStreams

    public func positionStream() -> AsyncStream<MPVPositionUpdate> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let current: MPVPositionUpdate? = self.lock.withLock {
                if self.isShuttingDown { return nil }
                self.positionContinuations[id] = continuation
                return MPVPositionUpdate(position: self._position, bufferedPosition: self._bufferedPosition)
            }
            if let current {
                continuation.yield(current)
            } else {
                continuation.finish()
            }
            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock { _ = self?.positionContinuations.removeValue(forKey: id) }
            }
        }
    }

    public func snapshotStream() -> AsyncStream<MPVPlaybackSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let current: MPVPlaybackSnapshot? = self.lock.withLock {
                if self.isShuttingDown { return nil }
                self.snapshotContinuations[id] = continuation
                return self._snapshot
            }
            if let current {
                continuation.yield(current)
            } else {
                continuation.finish()
            }
            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock { _ = self?.snapshotContinuations.removeValue(forKey: id) }
            }
        }
    }

    public func logStream() -> AsyncStream<MPVLogEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            let active = self.lock.withLock { () -> Bool in
                if self.isShuttingDown { return false }
                self.logContinuations[id] = continuation
                return true
            }
            if !active { continuation.finish() }
            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock { _ = self?.logContinuations.removeValue(forKey: id) }
            }
        }
    }

    public func endFileStream() -> AsyncStream<MPVEndFileEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            let active = self.lock.withLock { () -> Bool in
                if self.isShuttingDown { return false }
                self.endFileContinuations[id] = continuation
                return true
            }
            if !active { continuation.finish() }
            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock { _ = self?.endFileContinuations.removeValue(forKey: id) }
            }
        }
    }

    // MARK: - Playback Controls

    /// Opens a local file path or remote HTTP(S) URL with optional HTTP headers, start offset,
    /// and per-open `userAgent` override. Uses `MPV_FORMAT_NODE_ARRAY` for `http-header-fields`
    /// so header values containing commas (e.g. `X-Emby-Authorization`) are preserved verbatim.
    @discardableResult
    public func open(
        url: String,
        headers: [String: String] = [:],
        startSeconds: TimeInterval? = nil,
        autoPlay: Bool = true,
        userAgent: String? = nil
    ) -> Bool {
        withActiveHandle { h in
            let headerItems = headers
                .sorted(by: { $0.key.lowercased() < $1.key.lowercased() })
                .map { "\($0.key): \($0.value)" }
            setStringArrayPropertyAsync(on: h, name: "http-header-fields", values: headerItems)

            if let userAgent, !userAgent.isEmpty {
                setPropertyStringAsync(on: h, name: "user-agent", value: userAgent)
            }

            if let startSeconds, startSeconds > 0 {
                setPropertyStringAsync(on: h, name: "start", value: String(format: "%.3f", startSeconds))
            } else {
                setPropertyStringAsync(on: h, name: "start", value: "0")
            }

            setPropertyStringAsync(on: h, name: "pause", value: autoPlay ? "no" : "yes")

            lock.withLock {
                _hasLoadedMedia = true
                _fileLoaded = false
                // Subtitles queued for the previous media belong to it; the new file gets its own.
                pendingExternalSubtitles.removeAll()
                _snapshot.isEOF = false
                _snapshot.errorMessage = nil
                // The previous file's driver must not leak into the next one.
                _snapshot.currentAudioOutput = nil
                _position = max(0, startSeconds ?? 0)
            }

            return commandAsync(on: h, ["loadfile", url, "replace"]) >= 0
        } ?? false
    }

    @discardableResult
    public func play() -> Bool {
        setProperty("pause", "no")
    }

    @discardableResult
    public func pause() -> Bool {
        setProperty("pause", "yes")
    }

    @discardableResult
    public func togglePlayPause() -> Bool {
        let paused = lock.withLock { _snapshot.isPaused }
        return paused ? play() : pause()
    }

    @discardableResult
    public func seek(to seconds: TimeInterval, exact: Bool = false) -> Bool {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let mode = exact ? "absolute+exact" : "absolute"
        return withActiveHandle { h in
            commandAsync(on: h, ["seek", String(format: "%.3f", clamped), mode]) >= 0
        } ?? false
    }

    @discardableResult
    public func setSpeed(_ speed: Double) -> Bool {
        let clamped = max(0.1, min(speed, 16.0))
        return setProperty("speed", String(format: "%.4f", clamped))
    }

    /// Sets mpv playback volume (supports 0–200 for boost mode).
    @discardableResult
    public func setVolume(_ volume: Double) -> Bool {
        let clamped = max(0.0, min(volume, 200.0))
        return setProperty("volume", String(format: "%.2f", clamped))
    }

    /// Selects an audio track by numeric id, or passes `nil` to disable audio (`no`).
    @discardableResult
    public func selectAudioTrack(id: Int?) -> Bool {
        guard let id else { return setProperty("aid", "no") }
        return setProperty("aid", String(id))
    }

    /// Selects a subtitle track by numeric id, or passes `nil` to disable subtitles (`no`).
    @discardableResult
    public func selectSubtitleTrack(id: Int?) -> Bool {
        guard let id else { return setProperty("sid", "no") }
        return setProperty("sid", String(id))
    }

    /// Adds an external subtitle file and optionally selects it.
    ///
    /// libmpv discards `sub-add` when no file has finished loading yet (it needs a demuxer to
    /// attach the track to). Remote streams — e.g. 4K 302 redirects — take seconds to reach
    /// `MPV_EVENT_FILE_LOADED` while an Emby sidecar `.srt` downloads in ~100 ms, so early
    /// requests are queued (deduped by path) and flushed once the file is loaded.
    @discardableResult
    public func addExternalSubtitle(path: String, select: Bool = true) -> Bool {
        let flag = select ? "select" : "auto"
        return withActiveHandle { h in
            let queued: Bool = lock.withLock {
                guard !_fileLoaded else { return false }
                if let index = pendingExternalSubtitles.firstIndex(where: { $0.path == path }) {
                    pendingExternalSubtitles[index] = (path: path, select: select)
                } else {
                    pendingExternalSubtitles.append((path: path, select: select))
                }
                return true
            }
            if queued { return true }
            return commandAsync(on: h, ["sub-add", path, flag]) >= 0
        } ?? false
    }

    /// Number of external subtitles waiting for the next `MPV_EVENT_FILE_LOADED` (diagnostics/tests).
    var pendingExternalSubtitleCount: Int {
        lock.withLock { pendingExternalSubtitles.count }
    }

    /// Sets subtitle delay in seconds (positive delays subtitle display).
    @discardableResult
    public func setSubtitleDelay(_ seconds: TimeInterval) -> Bool {
        let safe = seconds.isFinite ? seconds : 0
        return setProperty("sub-delay", String(format: "%.3f", safe))
    }

    /// Toggles raw ASS rendering inside libmpv (vs. SwiftUI learning subtitle overlay).
    @discardableResult
    public func setRawASSStyle(enabled: Bool) -> Bool {
        let value = enabled ? "yes" : "no"
        let okAss = setProperty("sub-ass", value)
        let okVis = setProperty("sub-visibility", value)
        return okAss && okVis
    }

    @discardableResult
    public func stop() -> Bool {
        withActiveHandle { h in
            lock.withLock {
                _hasLoadedMedia = false
                _fileLoaded = false
                pendingExternalSubtitles.removeAll()
                _snapshot.isPlaying = false
                _snapshot.isBuffering = false
                _snapshot.isEOF = false
                _snapshot.currentAudioOutput = nil
            }
            return commandAsync(on: h, ["stop"]) >= 0
        } ?? false
    }

    @discardableResult
    public func setProperty(_ name: String, _ value: String) -> Bool {
        withActiveHandle { h in
            controlQueue.sync {
                mpv_set_property_string(h, name, value) >= 0
            }
        } ?? false
    }

    /// Toggles observation of high-churn diagnostics properties (`video-bitrate`, `audio-bitrate`,
    /// `estimated-vf-fps`). Disabled by default; enable when the playback details HUD is open.
    public func setDiagnosticsObservationEnabled(_ enabled: Bool) {
        withActiveHandle { h in
            let changed = lock.withLock { () -> Bool in
                guard _diagnosticsObserved != enabled else { return false }
                _diagnosticsObserved = enabled
                return true
            }
            guard changed else { return }
            if enabled {
                _ = mpv_observe_property(h, ReplyID.audioBitrate.rawValue, "audio-bitrate", MPV_FORMAT_INT64)
                _ = mpv_observe_property(h, ReplyID.videoBitrate.rawValue, "video-bitrate", MPV_FORMAT_INT64)
                _ = mpv_observe_property(h, ReplyID.estimatedFps.rawValue, "estimated-vf-fps", MPV_FORMAT_DOUBLE)
            } else {
                _ = mpv_unobserve_property(h, ReplyID.audioBitrate.rawValue)
                _ = mpv_unobserve_property(h, ReplyID.videoBitrate.rawValue)
                _ = mpv_unobserve_property(h, ReplyID.estimatedFps.rawValue)
            }
        }
    }

    public func getPropertyString(_ name: String) -> String? {
        withActiveHandle { h -> String? in
            guard let cStr = mpv_get_property_string(h, name) else { return nil }
            defer { mpv_free(cStr) }
            return String(cString: cStr)
        } ?? nil
    }

    /// Audio output driver libmpv actually initialized (e.g. `"coreaudio"`); nil before playback.
    public func currentAudioOutput() -> String? {
        guard let value = getPropertyString("current-ao"),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return value
    }

    // MARK: - Render Context Integration

    /// Registers a teardown hook (called by `MPVVideoLayer`) so `shutdown()` frees
    /// the OpenGL render context under the layer's CGL lock before destroying `mpv_handle`.
    public func setRenderContextTeardown(_ teardown: (@Sendable () -> Void)?) {
        lock.withLock {
            self.renderContextTeardown = teardown
        }
    }

    /// Creates an OpenGL `mpv_render_context` bound to the caller's current CGL context.
    public func makeRenderContext(
        getProcAddress: @escaping @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?,
        context: UnsafeMutableRawPointer? = nil,
        advancedControl: Bool = true
    ) throws -> OpaquePointer {
        let result: Result<OpaquePointer, Error>? = withActiveHandle { h in
            if let existing = lock.withLock({ renderContext }) {
                return .success(existing)
            }

            let apiTypeStr = strdup(MPV_RENDER_API_TYPE_OPENGL)
            defer { free(apiTypeStr) }

            var glInit = mpv_opengl_init_params(
                get_proc_address: getProcAddress,
                get_proc_address_ctx: context
            )
            var advControl: Int32 = advancedControl ? 1 : 0

            var created: OpaquePointer?
            let rc: Int32 = withUnsafeMutablePointer(to: &glInit) { glPtr in
                withUnsafeMutablePointer(to: &advControl) { advPtr in
                    var params = (
                        mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: apiTypeStr),
                        mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: glPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_ADVANCED_CONTROL, data: advPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
                    )
                    return withUnsafeMutablePointer(to: &params) { tuplePtr in
                        tuplePtr.withMemoryRebound(to: mpv_render_param.self, capacity: 4) { bufPtr in
                            mpv_render_context_create(&created, h, bufPtr)
                        }
                    }
                }
            }

            guard rc >= 0, let ctx = created else {
                return .failure(MPVPlayerError.renderContextFailed(code: rc, message: Self.errorString(rc)))
            }

            lock.withLock {
                self.renderContext = ctx
            }
            return .success(ctx)
        }
        guard let result else {
            throw MPVPlayerError.alreadyShutDown
        }
        return try result.get()
    }

    /// Clears the stored render context pointer after the owner (`MPVVideoLayer`)
    /// has already called `mpv_render_context_free` under its own GL context lock.
    public func clearRenderContextReference() {
        lock.withLock {
            self.renderContext = nil
            self.renderContextTeardown = nil
        }
    }

    /// Frees the attached `mpv_render_context` if still owned by the engine.
    /// Safe to call multiple times.
    public func freeRenderContext() {
        let (ctx, teardown) = lock.withLock { () -> (OpaquePointer?, (@Sendable () -> Void)?) in
            let current = renderContext
            let hook = renderContextTeardown
            renderContext = nil
            renderContextTeardown = nil
            return (current, hook)
        }
        if let teardown {
            teardown()
            return
        }
        if let ctx {
            mpv_render_context_set_update_callback(ctx, nil, nil)
            mpv_render_context_free(ctx)
        }
    }

    // MARK: - Shutdown

    /// Cleanly wakes the event loop, waits for in-flight handle calls, frees any attached render context,
    /// and destroys `mpv_handle`. Idempotent and safe from any thread.
    public func shutdown() {
        let (h, shouldWait, posConts, snapConts, logConts, endConts) =
            lock.withLock { () -> (
                OpaquePointer?,
                Bool,
                [AsyncStream<MPVPositionUpdate>.Continuation],
                [AsyncStream<MPVPlaybackSnapshot>.Continuation],
                [AsyncStream<MPVLogEvent>.Continuation],
                [AsyncStream<MPVEndFileEvent>.Continuation]
            ) in
                if isShutdownComplete || isShuttingDown {
                    return (nil, false, [], [], [], [])
                }
                isShuttingDown = true
                let currentHandle = handle
                let currentThread = eventThread
                let isSameThread = currentThread != nil && currentThread == Thread.current
                let waitForLoop = hasEventLoop && !isSameThread

                let p = Array(positionContinuations.values)
                let s = Array(snapshotContinuations.values)
                let l = Array(logContinuations.values)
                let e = Array(endFileContinuations.values)
                positionContinuations.removeAll()
                snapshotContinuations.removeAll()
                logContinuations.removeAll()
                endFileContinuations.removeAll()
                _onPosition = nil
                _onSnapshot = nil
                _onLog = nil
                _onEndFile = nil
                return (currentHandle, waitForLoop, p, s, l, e)
            }

        guard let h else { return }

        // Finish all async streams before tearing down C handles.
        for c in posConts { c.finish() }
        for c in snapConts { c.finish() }
        for c in logConts { c.finish() }
        for c in endConts { c.finish() }

        // 1. Stop the event loop cleanly via wakeup (not counted in inFlightHandleCalls).
        mpv_wakeup(h)
        if shouldWait {
            eventLoopExited.wait()
        }

        // 2. Wait for all in-flight handle calls (command/setProperty/getPropertyString/makeRenderContext)
        //    to return so mpv_terminate_destroy cannot race with an active C call.
        lock.lock()
        while inFlightHandleCalls > 0 {
            lock.wait()
        }
        let teardown = renderContextTeardown
        let remainingCtx = renderContext
        renderContextTeardown = nil
        renderContext = nil
        lock.unlock()

        // 3. Strictly free mpv_render_context before mpv_terminate_destroy.
        if let teardown {
            teardown()
        } else if let remainingCtx {
            mpv_render_context_set_update_callback(remainingCtx, nil, nil)
            mpv_render_context_free(remainingCtx)
        }

        // 4. Terminate and destroy mpv_handle.
        lock.withLock {
            handle = nil
            eventThread = nil
            isShutdownComplete = true
        }
        mpv_terminate_destroy(h)
    }

    // MARK: - Event Loop & Property Handling

    private static func observeProperties(on h: OpaquePointer) {
        _ = mpv_observe_property(h, ReplyID.timePos.rawValue, "time-pos", MPV_FORMAT_DOUBLE)
        _ = mpv_observe_property(h, ReplyID.duration.rawValue, "duration", MPV_FORMAT_DOUBLE)
        _ = mpv_observe_property(h, ReplyID.demuxerCacheTime.rawValue, "demuxer-cache-time", MPV_FORMAT_DOUBLE)
        _ = mpv_observe_property(h, ReplyID.pause.rawValue, "pause", MPV_FORMAT_FLAG)
        _ = mpv_observe_property(h, ReplyID.pausedForCache.rawValue, "paused-for-cache", MPV_FORMAT_FLAG)
        _ = mpv_observe_property(h, ReplyID.eofReached.rawValue, "eof-reached", MPV_FORMAT_FLAG)
        _ = mpv_observe_property(h, ReplyID.volume.rawValue, "volume", MPV_FORMAT_DOUBLE)
        _ = mpv_observe_property(h, ReplyID.speed.rawValue, "speed", MPV_FORMAT_DOUBLE)
        _ = mpv_observe_property(h, ReplyID.trackList.rawValue, "track-list", MPV_FORMAT_NODE)
        _ = mpv_observe_property(h, ReplyID.chapterList.rawValue, "chapter-list", MPV_FORMAT_NODE)
        _ = mpv_observe_property(h, ReplyID.videoParams.rawValue, "video-params", MPV_FORMAT_NODE)
        _ = mpv_observe_property(h, ReplyID.audioParams.rawValue, "audio-params", MPV_FORMAT_NODE)
        _ = mpv_observe_property(h, ReplyID.hwdecCurrent.rawValue, "hwdec-current", MPV_FORMAT_STRING)
        _ = mpv_observe_property(h, ReplyID.aid.rawValue, "aid", MPV_FORMAT_INT64)
        _ = mpv_observe_property(h, ReplyID.sid.rawValue, "sid", MPV_FORMAT_INT64)
        _ = mpv_observe_property(h, ReplyID.currentAO.rawValue, "current-ao", MPV_FORMAT_STRING)
    }

    private func runEventLoop() {
        defer { eventLoopExited.signal() }
        guard let h = lock.withLock({ handle }) else { return }

        while true {
            let shuttingDown = lock.withLock { isShuttingDown }
            if shuttingDown { break }

            guard let eventPtr = mpv_wait_event(h, -1) else { break }
            let event = eventPtr.pointee

            if event.event_id == MPV_EVENT_NONE {
                continue
            }
            if event.event_id == MPV_EVENT_SHUTDOWN {
                break
            }

            switch event.event_id {
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let propPtr = event.data?.assumingMemoryBound(to: mpv_event_property.self) else {
                    continue
                }
                handlePropertyChange(replyID: event.reply_userdata, property: propPtr.pointee)

            case MPV_EVENT_LOG_MESSAGE:
                guard let msgPtr = event.data?.assumingMemoryBound(to: mpv_event_log_message.self) else {
                    continue
                }
                let msg = msgPtr.pointee
                let prefix = msg.prefix.map { String(cString: $0) } ?? "mpv"
                let level = msg.level.map { String(cString: $0) } ?? "info"
                let text = msg.text.map { String(cString: $0) } ?? ""
                let logEvent = MPVLogEvent(prefix: prefix, level: level, text: text)
                logBridge.forward(logEvent)
                emitLog(logEvent)

            case MPV_EVENT_END_FILE:
                guard let endPtr = event.data?.assumingMemoryBound(to: mpv_event_end_file.self) else {
                    continue
                }
                let end = endPtr.pointee
                let reason = MPVEndFileReason(mpvReason: end.reason)
                let errMsg: String? = end.error < 0 ? Self.errorString(end.error) : nil
                let endEvent = MPVEndFileEvent(reason: reason, errorCode: end.error, errorMessage: errMsg)
                updateSnapshot { snap in
                    if reason == .eof {
                        snap.isEOF = true
                        snap.isPlaying = false
                    } else if reason == .error {
                        snap.errorMessage = errMsg
                        snap.isPlaying = false
                    } else if reason == .stop {
                        snap.isPlaying = false
                    }
                    snap.currentAudioOutput = nil
                    self._hasLoadedMedia = false
                    self._fileLoaded = false
                }
                emitEndFile(endEvent)

            case MPV_EVENT_START_FILE:
                // Pending subtitles are deliberately kept: they were queued for this very open
                // and must survive until FILE_LOADED actually attaches them.
                updateSnapshot { snap in
                    snap.isEOF = false
                    snap.errorMessage = nil
                    snap.currentAudioOutput = nil
                    self._hasLoadedMedia = true
                    self._fileLoaded = false
                    snap.isPlaying = !snap.isPaused
                }

            case MPV_EVENT_FILE_LOADED:
                updateSnapshot { snap in
                    snap.isEOF = false
                    self._hasLoadedMedia = true
                    self._fileLoaded = true
                    snap.isPlaying = !snap.isPaused
                }
                let pendingSubtitles = lock.withLock { () -> [(path: String, select: Bool)] in
                    guard !pendingExternalSubtitles.isEmpty else { return [] }
                    let drained = pendingExternalSubtitles
                    pendingExternalSubtitles.removeAll()
                    return drained
                }
                for subtitle in pendingSubtitles {
                    _ = commandAsync(on: h, ["sub-add", subtitle.path, subtitle.select ? "select" : "auto"])
                }

            default:
                break
            }
        }
    }

    private func handlePropertyChange(replyID: UInt64, property: mpv_event_property) {
        guard let id = ReplyID(rawValue: replyID) else { return }

        switch id {
        case .timePos:
            guard property.format == MPV_FORMAT_DOUBLE, let ptr = property.data?.assumingMemoryBound(to: Double.self) else {
                return
            }
            let pos = max(0, ptr.pointee.isFinite ? ptr.pointee : 0)
            updatePosition(position: pos, bufferedPosition: nil)

        case .demuxerCacheTime:
            guard property.format == MPV_FORMAT_DOUBLE, let ptr = property.data?.assumingMemoryBound(to: Double.self) else {
                return
            }
            let buf = max(0, ptr.pointee.isFinite ? ptr.pointee : 0)
            updatePosition(position: nil, bufferedPosition: buf)

        case .duration:
            guard property.format == MPV_FORMAT_DOUBLE, let ptr = property.data?.assumingMemoryBound(to: Double.self) else {
                return
            }
            let dur = max(0, ptr.pointee.isFinite ? ptr.pointee : 0)
            updateSnapshot { $0.duration = dur }

        case .pause:
            guard property.format == MPV_FORMAT_FLAG, let ptr = property.data?.assumingMemoryBound(to: Int32.self) else {
                return
            }
            let paused = ptr.pointee != 0
            updateSnapshot { snap in
                snap.isPaused = paused
                snap.isPlaying = !paused && self._hasLoadedMedia && !snap.isEOF
            }

        case .pausedForCache:
            guard property.format == MPV_FORMAT_FLAG, let ptr = property.data?.assumingMemoryBound(to: Int32.self) else {
                return
            }
            updateSnapshot { $0.isBuffering = ptr.pointee != 0 }

        case .eofReached:
            guard property.format == MPV_FORMAT_FLAG, let ptr = property.data?.assumingMemoryBound(to: Int32.self) else {
                return
            }
            let eof = ptr.pointee != 0
            updateSnapshot { snap in
                snap.isEOF = eof
                if eof { snap.isPlaying = false }
            }

        case .volume:
            guard property.format == MPV_FORMAT_DOUBLE, let ptr = property.data?.assumingMemoryBound(to: Double.self) else {
                return
            }
            updateSnapshot { $0.volume = ptr.pointee }

        case .speed:
            guard property.format == MPV_FORMAT_DOUBLE, let ptr = property.data?.assumingMemoryBound(to: Double.self) else {
                return
            }
            updateSnapshot { $0.speed = ptr.pointee }

        case .trackList:
            guard property.format == MPV_FORMAT_NODE, let ptr = property.data?.assumingMemoryBound(to: mpv_node.self) else {
                return
            }
            let tracks = Self.parseTrackList(node: ptr.pointee)
            updateSnapshot { $0.tracks = tracks }

        case .chapterList:
            guard property.format == MPV_FORMAT_NODE, let ptr = property.data?.assumingMemoryBound(to: mpv_node.self) else {
                return
            }
            let chapters = parseMpvChapters(node: ptr.pointee)
            updateSnapshot { $0.chapters = chapters }

        case .videoParams:
            guard property.format == MPV_FORMAT_NODE, let ptr = property.data?.assumingMemoryBound(to: mpv_node.self) else {
                return
            }
            let params = Self.parseVideoParams(node: ptr.pointee)
            updateSnapshot { $0.videoParams = params }

        case .audioParams:
            guard property.format == MPV_FORMAT_NODE, let ptr = property.data?.assumingMemoryBound(to: mpv_node.self) else {
                return
            }
            let params = Self.parseAudioParams(node: ptr.pointee)
            updateSnapshot { $0.audioParams = params }

        case .audioBitrate:
            guard property.format == MPV_FORMAT_INT64, let ptr = property.data?.assumingMemoryBound(to: Int64.self) else {
                return
            }
            updateSnapshot { $0.audioBitrate = max(0, Int(ptr.pointee)) }

        case .videoBitrate:
            guard property.format == MPV_FORMAT_INT64, let ptr = property.data?.assumingMemoryBound(to: Int64.self) else {
                return
            }
            updateSnapshot { $0.videoBitrate = max(0, Int(ptr.pointee)) }

        case .estimatedFps:
            guard property.format == MPV_FORMAT_DOUBLE, let ptr = property.data?.assumingMemoryBound(to: Double.self) else {
                return
            }
            let fps = ptr.pointee.isFinite ? max(0, ptr.pointee) : 0
            updateSnapshot { $0.estimatedFps = fps }

        case .hwdecCurrent:
            guard property.format == MPV_FORMAT_STRING,
                  let ptr = property.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self),
                  let cStr = ptr.pointee else {
                updateSnapshot { $0.hwdecCurrent = "" }
                return
            }
            updateSnapshot { $0.hwdecCurrent = String(cString: cStr) }

        case .subText:
            guard property.format == MPV_FORMAT_STRING,
                  let ptr = property.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self),
                  let cStr = ptr.pointee else {
                updateSnapshot { $0.subText = "" }
                return
            }
            updateSnapshot { $0.subText = String(cString: cStr) }

        case .aid:
            if property.format == MPV_FORMAT_INT64, let ptr = property.data?.assumingMemoryBound(to: Int64.self) {
                updateSnapshot { $0.audioTrackId = Int(ptr.pointee) }
            } else {
                updateSnapshot { $0.audioTrackId = nil }
            }

        case .sid:
            if property.format == MPV_FORMAT_INT64, let ptr = property.data?.assumingMemoryBound(to: Int64.self) {
                updateSnapshot { $0.subtitleTrackId = Int(ptr.pointee) }
            } else {
                updateSnapshot { $0.subtitleTrackId = nil }
            }

        case .currentAO:
            guard property.format == MPV_FORMAT_STRING,
                  let ptr = property.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self),
                  let cStr = ptr.pointee else {
                updateSnapshot { $0.currentAudioOutput = nil }
                return
            }
            let value = String(cString: cStr).trimmingCharacters(in: .whitespacesAndNewlines)
            updateSnapshot { $0.currentAudioOutput = value.isEmpty ? nil : value }
        }
    }

    // MARK: - Emission Helpers

    private func updatePosition(position newPos: TimeInterval?, bufferedPosition newBuf: TimeInterval?) {
        let now = ProcessInfo.processInfo.systemUptime
        let payload: (MPVPositionUpdate, (@Sendable (MPVPositionUpdate) -> Void)?, [AsyncStream<MPVPositionUpdate>.Continuation])? =
            lock.withLock {
                let prevPos = _position
                if let newPos { _position = newPos }
                if let newBuf { _bufferedPosition = newBuf }

                let jumped = abs(_position - prevPos) > 0.5
                let elapsed = now - _lastPositionEmitTime
                guard jumped || elapsed >= positionThrottleInterval else { return nil }

                _lastPositionEmitTime = now
                let update = MPVPositionUpdate(position: _position, bufferedPosition: _bufferedPosition)
                return (update, _onPosition, Array(positionContinuations.values))
            }

        guard let (update, cb, conts) = payload else { return }
        cb?(update)
        for c in conts { c.yield(update) }
    }

    private func updateSnapshot(_ mutate: (inout MPVPlaybackSnapshot) -> Void) {
        let payload: (MPVPlaybackSnapshot, (@Sendable (MPVPlaybackSnapshot) -> Void)?, [AsyncStream<MPVPlaybackSnapshot>.Continuation])? =
            lock.withLock {
                let previous = _snapshot
                mutate(&_snapshot)
                guard _snapshot != previous else { return nil }
                return (_snapshot, _onSnapshot, Array(snapshotContinuations.values))
            }
        guard let payload else { return }
        payload.1?(payload.0)
        for c in payload.2 { c.yield(payload.0) }
    }

    private func emitLog(_ event: MPVLogEvent) {
        let (cb, conts) = lock.withLock { (_onLog, Array(logContinuations.values)) }
        cb?(event)
        for c in conts { c.yield(event) }
    }

    private func emitEndFile(_ event: MPVEndFileEvent) {
        let (cb, conts) = lock.withLock { (_onEndFile, Array(endFileContinuations.values)) }
        cb?(event)
        for c in conts { c.yield(event) }
    }

    // MARK: - C Helpers

    /// Executes `body` with the active `mpv_handle` while tracking it as in-flight so
    /// `shutdown()` waits for `body` to return before calling `mpv_terminate_destroy`.
    private func withActiveHandle<T>(_ body: (OpaquePointer) -> T) -> T? {
        lock.lock()
        guard !isShuttingDown, let h = handle else {
            lock.unlock()
            return nil
        }
        inFlightHandleCalls += 1
        lock.unlock()

        defer {
            lock.lock()
            inFlightHandleCalls -= 1
            if inFlightHandleCalls == 0 && isShuttingDown {
                lock.broadcast()
            }
            lock.unlock()
        }
        return body(h)
    }

    @discardableResult
    private func commandAsync(on h: OpaquePointer, _ args: [String]) -> Int32 {
        controlQueue.sync {
            var cStrings = args.map { strdup($0) }
            cStrings.append(nil)
            defer {
                for ptr in cStrings where ptr != nil {
                    free(ptr)
                }
            }
            return cStrings.withUnsafeMutableBufferPointer { buf in
                buf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buf.count) { rebound in
                    mpv_command_async(h, 0, rebound)
                }
            }
        }
    }

    @discardableResult
    private func setPropertyStringAsync(on h: OpaquePointer, name: String, value: String) -> Int32 {
        controlQueue.sync {
            value.withCString { valuePtr in
                var ptr: UnsafePointer<CChar>? = valuePtr
                return mpv_set_property_async(h, 0, name, MPV_FORMAT_STRING, &ptr)
            }
        }
    }

    @discardableResult
    private func setStringArrayPropertyAsync(on h: OpaquePointer, name: String, values: [String]) -> Int32 {
        controlQueue.sync {
            let cStrings: [UnsafeMutablePointer<CChar>?] = values.map { strdup($0) }
            defer {
                for ptr in cStrings where ptr != nil {
                    free(ptr)
                }
            }
            var nodes: [mpv_node] = cStrings.map { cStr in
                var node = mpv_node()
                node.format = MPV_FORMAT_STRING
                node.u.string = cStr
                return node
            }
            return nodes.withUnsafeMutableBufferPointer { buf in
                var list = mpv_node_list(num: Int32(buf.count), values: buf.baseAddress, keys: nil)
                return withUnsafeMutablePointer(to: &list) { listPtr in
                    var root = mpv_node()
                    root.format = MPV_FORMAT_NODE_ARRAY
                    root.u.list = listPtr
                    return mpv_set_property_async(h, 0, name, MPV_FORMAT_NODE, &root)
                }
            }
        }
    }

    private static func errorString(_ code: Int32) -> String {
        guard let cStr = mpv_error_string(code) else { return "mpv error \(code)" }
        return String(cString: cStr)
    }

    // MARK: - Node Parsers

    static func parseTrackList(node: mpv_node) -> [MPVTrack] {
        guard node.format == MPV_FORMAT_NODE_ARRAY, let listPtr = node.u.list else { return [] }
        let list = listPtr.pointee
        let count = Int(list.num)
        guard count > 0, let values = list.values else { return [] }

        var tracks: [MPVTrack] = []
        tracks.reserveCapacity(count)

        for i in 0..<count {
            let map = nodeMap(values[i])
            guard let id = map["id"]?.intValue,
                  let typeStr = map["type"]?.stringValue else { continue }
            let kind: MPVTrackKind
            switch typeStr {
            case "video": kind = .video
            case "audio": kind = .audio
            case "sub": kind = .subtitle
            default: continue
            }
            tracks.append(MPVTrack(
                id: id,
                kind: kind,
                title: map["title"]?.stringValue,
                lang: map["lang"]?.stringValue,
                codec: map["codec"]?.stringValue,
                isDefault: map["default"]?.boolValue ?? false,
                isForced: map["forced"]?.boolValue ?? false,
                isExternal: map["external"]?.boolValue ?? false,
                isSelected: map["selected"]?.boolValue ?? false,
                externalFilename: map["external-filename"]?.stringValue
            ))
        }
        return tracks
    }

    static func parseVideoParams(node: mpv_node) -> MPVVideoParams {
        let map = nodeMap(node)
        guard !map.isEmpty else { return MPVVideoParams() }
        return MPVVideoParams(
            width: map["w"]?.intValue ?? 0,
            height: map["h"]?.intValue ?? 0,
            displayWidth: map["dw"]?.intValue ?? 0,
            displayHeight: map["dh"]?.intValue ?? 0,
            par: map["par"]?.doubleValue ?? 0,
            pixelFormat: map["pixelformat"]?.stringValue ?? "",
            hwPixelFormat: map["hw-pixelformat"]?.stringValue ?? "",
            colormatrix: map["colormatrix"]?.stringValue ?? "",
            colorlevels: map["colorlevels"]?.stringValue ?? "",
            primaries: map["primaries"]?.stringValue ?? "",
            gamma: map["gamma"]?.stringValue ?? "",
            sigPeak: map["sig-peak"]?.doubleValue ?? 0
        )
    }

    static func parseAudioParams(node: mpv_node) -> MPVAudioParams {
        let map = nodeMap(node)
        guard !map.isEmpty else { return MPVAudioParams() }
        return MPVAudioParams(
            sampleRate: map["samplerate"]?.intValue ?? 0,
            channelCount: map["channel-count"]?.intValue ?? 0,
            hrChannels: map["hr-channels"]?.stringValue ?? "",
            format: map["format"]?.stringValue ?? ""
        )
    }

    private enum NodeValue {
        case string(String)
        case int64(Int64)
        case double(Double)
        case flag(Bool)

        var stringValue: String? {
            if case .string(let s) = self { return s }
            return nil
        }

        var intValue: Int? {
            switch self {
            case .int64(let i): return Int(i)
            case .double(let d): return Int(d)
            case .string(let s): return Int(s)
            case .flag: return nil
            }
        }

        var doubleValue: Double? {
            switch self {
            case .double(let d): return d
            case .int64(let i): return Double(i)
            case .string(let s): return Double(s)
            case .flag: return nil
            }
        }

        var boolValue: Bool? {
            if case .flag(let b) = self { return b }
            return nil
        }
    }

    private static func nodeMap(_ node: mpv_node) -> [String: NodeValue] {
        guard node.format == MPV_FORMAT_NODE_MAP, let mapPtr = node.u.list else { return [:] }
        let map = mapPtr.pointee
        let count = Int(map.num)
        guard count > 0, let keys = map.keys, let values = map.values else { return [:] }

        var dict: [String: NodeValue] = [:]
        dict.reserveCapacity(count)
        for i in 0..<count {
            guard let keyPtr = keys[i] else { continue }
            let key = String(cString: keyPtr)
            let v = values[i]
            switch v.format {
            case MPV_FORMAT_STRING:
                if let s = v.u.string { dict[key] = .string(String(cString: s)) }
            case MPV_FORMAT_INT64:
                dict[key] = .int64(v.u.int64)
            case MPV_FORMAT_DOUBLE:
                dict[key] = .double(v.u.double_)
            case MPV_FORMAT_FLAG:
                dict[key] = .flag(v.u.flag != 0)
            default:
                break
            }
        }
        return dict
    }
}

private extension NSLocking {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
