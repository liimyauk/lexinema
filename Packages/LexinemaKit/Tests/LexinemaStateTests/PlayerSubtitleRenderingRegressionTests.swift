import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaSources
import LexinemaState
@testable import LexinemaPlayback
@testable import LexinemaUI
import Testing

/// Regression coverage for the "no subtitles" defect: libmpv was created with
/// `sub-visibility = no` and the view model never flipped it back when a subtitle track
/// became selected while the learning overlay was not rendering.
@Suite("Player libmpv Subtitle Visibility Regression Tests")
@MainActor
struct PlayerSubtitleRenderingRegressionTests {
    /// `SettingsStore.init` does not read `MemoryPrefsBackend` until `await store.load()`,
    /// so `AppState.init` → `SettingsModel.init` resets the process-global L10n language
    /// to `.system` (`.simplifiedChinese`). Always save/restore `S.currentLanguage`
    /// synchronously around `try AppState(...)` with no `await` in between.
    private func stablePrefs() -> MemoryPrefsBackend {
        let wire = S.currentLanguage == .english
            ? AppLanguage.english.wire
            : AppLanguage.simplifiedChinese.wire
        return MemoryPrefsBackend([SettingsStore.keyLanguage: wire])
    }

    private func makeState() throws -> (AppState, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-subtitle-regression-\(UUID().uuidString)", isDirectory: true)
        let previousLanguage = S.currentLanguage
        let state = try AppState(
            supportDirectoryOverride: dir,
            prefsBackend: stablePrefs(),
            keychainBackend: MemoryKeychainBackend(),
            windowHost: RecordingWindowHost()
        )
        // Defensive: never leave the process-global L10n language switched by this suite.
        S.useLanguage(previousLanguage)
        return (state, dir)
    }

    /// Builds a real headless libmpv engine (`vo=null` / `ao=null`) so `getPropertyString`
    /// reflects what the app actually writes to libmpv.
    private func makeViewModel(state: AppState) -> PlayerViewModel {
        PlayerViewModel(
            appState: state,
            engineFactory: { _ in
                try MPVPlayerEngine(vo: "null", ao: "null", hwdec: "no", logLevel: "warn")
            }
        )
    }

    private func textSubtitleTrack(id: Int = 1, codec: String = "subrip") -> MPVTrack {
        MPVTrack(id: id, kind: .subtitle, title: "English", lang: "eng", codec: codec, isSelected: true)
    }

    private func snapshot(
        subtitleTrackId: Int?,
        tracks: [MPVTrack]
    ) -> MPVPlaybackSnapshot {
        MPVPlaybackSnapshot(
            isPlaying: true,
            isPaused: false,
            duration: 600,
            audioTrackId: 1,
            subtitleTrackId: subtitleTrackId,
            tracks: [MPVTrack(id: 1, kind: .audio, title: "AAC", lang: "eng", codec: "aac", isSelected: true)] + tracks
        )
    }

    @Test("Non-learning playback turns sub-visibility on when a subtitle track gets selected")
    func nonLearningShowsLibmpvSubtitles() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.learningMode = false

        let vm = makeViewModel(state: state)
        vm.start(window: nil)

        #expect(vm.engine?.getPropertyString("sub-visibility") == "no")

        let track = textSubtitleTrack()
        vm.handleSnapshot(snapshot(subtitleTrackId: track.id, tracks: [track]))

        #expect(vm.selectedSubtitleTrackId == track.id)
        #expect(vm.engine?.getPropertyString("sub-visibility") == "yes")
        await vm.teardown()
    }

    @Test("libmpv auto-selected subtitle track (sid unresolved) still enables rendering")
    func autoSelectedTrackEnablesVisibility() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.learningMode = false

        let vm = makeViewModel(state: state)
        vm.start(window: nil)

        // `sid` stays nil right after file load; only the track-list selection flag is set.
        let track = textSubtitleTrack(id: 2)
        vm.handleSnapshot(snapshot(subtitleTrackId: nil, tracks: [track]))

        #expect(vm.selectedSubtitleTrackId == 2)
        #expect(vm.engine?.getPropertyString("sub-visibility") == "yes")
        await vm.teardown()
    }

    @Test("Turning subtitles off hides libmpv subtitles again")
    func disablingSubtitlesHidesThem() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.learningMode = false

        let vm = makeViewModel(state: state)
        vm.start(window: nil)

        let track = textSubtitleTrack()
        vm.handleSnapshot(snapshot(subtitleTrackId: track.id, tracks: [track]))
        #expect(vm.engine?.getPropertyString("sub-visibility") == "yes")

        vm.selectSubtitleTrack(id: nil)
        #expect(vm.engine?.getPropertyString("sub-visibility") == "no")
        await vm.teardown()
    }

    @Test("Learning mode with text cues keeps libmpv hidden to avoid doubled subtitles")
    func learningModeWithCuesHidesLibmpv() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.learningMode = true

        let vm = makeViewModel(state: state)
        vm.start(window: nil)
        vm.cues = [SubtitleCue(start: 0, end: 2, text: "Hello there")]

        let track = textSubtitleTrack()
        vm.handleSnapshot(snapshot(subtitleTrackId: track.id, tracks: [track]))

        #expect(vm.shouldRenderLearningOverlay == true)
        #expect(vm.engine?.getPropertyString("sub-visibility") == "no")
        await vm.teardown()
    }

    @Test("Bitmap (PGS) subtitle track falls back to libmpv rendering even in learning mode")
    func bitmapTrackFallsBackToLibmpv() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.learningMode = true

        let vm = makeViewModel(state: state)
        vm.start(window: nil)
        vm.cues = [SubtitleCue(start: 0, end: 2, text: "Hello there")]

        let pgs = MPVTrack(id: 3, kind: .subtitle, title: "PGS", lang: "eng", codec: "hdmv_pgs_subtitle", isSelected: true)
        vm.handleSnapshot(snapshot(subtitleTrackId: pgs.id, tracks: [pgs]))

        #expect(vm.shouldRenderLearningOverlay == false)
        #expect(vm.engine?.getPropertyString("sub-visibility") == "yes")
        await vm.teardown()
    }

    @Test("Toggling learning mode off flips libmpv subtitles back on")
    func togglingLearningModeOffRevealsLibmpv() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.learningMode = true

        let vm = makeViewModel(state: state)
        vm.start(window: nil)
        await drainInitialSnapshot(vm)

        let track = textSubtitleTrack()
        vm.cues = [SubtitleCue(start: 0, end: 2, text: "Hello there")]
        vm.handleSnapshot(snapshot(subtitleTrackId: track.id, tracks: [track]))
        #expect(vm.selectedSubtitleTrackId == track.id)
        #expect(vm.engine?.getPropertyString("sub-visibility") == "no")

        state.settings.learningMode = false
        let flipped = await waitFor(timeoutSeconds: 2.0) {
            vm.engine?.getPropertyString("sub-visibility") == "yes"
        }
        #expect(flipped)
        await vm.teardown()
    }

    @Test("Restoring the remembered subtitle track enables libmpv visibility")
    func restoredTrackMemoryEnablesVisibility() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.learningMode = false
        state.settings.autoSelectTrack = false

        // track_selections.source_id references sources(id), so the row must exist first.
        try state.database.run("INSERT INTO sources (id, type, name) VALUES (1, 'emby', 'Test Emby')")
        state.trackSelections.saveSubtitle(1, "movie-1", ordinal: 0, path: nil)
        #expect(state.trackSelections.get(1, "movie-1").subtitleRemembered == true)
        #expect(state.trackSelections.get(1, "movie-1").subtitleOrdinal == 0)

        let vm = makeViewModel(state: state)
        vm.start(window: nil)

        // Empty target: nothing to open in libmpv, so the test drives snapshots itself.
        let item = QueueItem(
            key: "test-restore",
            title: "Movie",
            target: StreamTarget(),
            sourceId: "1",
            remoteItemId: "movie-1",
            entryKind: "movie",
            sourceType: SourceKind.local.wire
        )
        state.playbackQueue.playSingle(item, openWindow: false)
        try await Task.sleep(nanoseconds: 150_000_000)

        let track = MPVTrack(id: 1, kind: .subtitle, title: "English", lang: "eng", codec: "subrip", isSelected: false)
        vm.handleSnapshot(snapshot(subtitleTrackId: nil, tracks: [track]))

        #expect(vm.selectedSubtitleTrackId == track.id)
        #expect(vm.engine?.getPropertyString("sub-visibility") == "yes")
        await vm.teardown()
    }

    @Test("Auto-selecting the preferred subtitle language enables libmpv visibility")
    func autoSelectPreferredLanguageEnablesVisibility() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.learningMode = false
        state.settings.autoSelectTrack = true
        state.settings.preferredSubtitleLanguages = "zh-CN"

        let vm = makeViewModel(state: state)
        vm.start(window: nil)

        let item = QueueItem(
            key: "test-autoselect",
            title: "Movie",
            target: StreamTarget(),
            sourceId: "2",
            remoteItemId: "movie-2",
            entryKind: "movie",
            sourceType: SourceKind.local.wire
        )
        state.playbackQueue.playSingle(item, openWindow: false)
        try await Task.sleep(nanoseconds: 150_000_000)

        let zh = MPVTrack(id: 1, kind: .subtitle, title: "简体中文", lang: "zh-CN", codec: "subrip", isSelected: false)
        let en = MPVTrack(id: 2, kind: .subtitle, title: "English", lang: "eng", codec: "subrip", isSelected: false)
        vm.handleSnapshot(snapshot(subtitleTrackId: nil, tracks: [zh, en]))

        #expect(vm.selectedSubtitleTrackId == zh.id)
        #expect(vm.engine?.getPropertyString("sub-visibility") == "yes")
        await vm.teardown()
    }

    @Test("Remote Emby external subtitle fetch carries stream headers")
    func remoteExternalSubtitleCarriesHeaders() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-subtitle-remote-\(UUID().uuidString)", isDirectory: true)
        let transport = RecordingHTTPTransport(body: Data("1\n00:00:01,000 --> 00:00:03,000\nHello remote\n".utf8))
        let previousLanguage = S.currentLanguage
        let state = try AppState(
            supportDirectoryOverride: dir,
            prefsBackend: stablePrefs(),
            keychainBackend: MemoryKeychainBackend(),
            windowHost: RecordingWindowHost(),
            httpTransport: transport
        )
        S.useLanguage(previousLanguage)
        defer { try? FileManager.default.removeItem(at: dir) }
        // Keep the local playback-cache proxy out of the picture so the direct
        // `httpTransport` fallback is the one that runs.
        state.settings.cacheMode = .off
        state.settings.learningMode = false
        state.settings.preferredSubtitleLanguages = "eng"
        try await Task.sleep(nanoseconds: 150_000_000)

        let vm = makeViewModel(state: state)
        vm.start(window: nil)

        let item = QueueItem(
            key: "test-remote-sub",
            title: "Movie",
            target: StreamTarget(url: nil, headers: ["X-Emby-Token": "tok-123", "User-Agent": "Lexinema/1.0.0"]),
            sourceId: "ephemeral-emby",
            remoteItemId: "7584",
            entryKind: "movie",
            sourceType: SourceKind.emby.wire
        )
        vm.loadItem(item)
        try await Task.sleep(nanoseconds: 150_000_000)

        let stream = JellyfinExternalSubtitleStream(
            index: 0,
            language: "eng",
            displayTitle: "English",
            deliveryUrl: "https://emby.example/Videos/7584/subs.srt",
            mediaSourceId: "mediasource_7584",
            codec: "srt"
        )
        await vm.loadSubtitlesForCurrentItem(item, serverSubtitles: [stream], resolvedSource: nil)

        let subtitleRequests = transport.requests.filter { $0.url.host() == "emby.example" }
        #expect(subtitleRequests.count == 1)
        #expect(subtitleRequests.first?.headers["X-Emby-Token"] == "tok-123")
        #expect(subtitleRequests.first?.headers["User-Agent"] == "Lexinema/1.0.0")
        #expect(!vm.cues.isEmpty)
        await vm.teardown()
    }

    @Test("External subtitle added before FILE_LOADED is flushed once the file loads")
    func earlyExternalSubtitleIsFlushedAfterFileLoad() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-sub-queue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mp4 = try makeTinyMP4(in: dir)
        let sidecar = dir.appendingPathComponent("sidecar.srt")
        try "1\n00:00:00,000 --> 00:00:01,000\nHello sidecar\n".write(to: sidecar, atomically: true, encoding: .utf8)

        let engine = try MPVPlayerEngine(vo: "null", ao: "null", hwdec: "no", logLevel: "warn")
        defer { engine.shutdown() }

        #expect(engine.open(url: mp4.path, autoPlay: false))
        // Emby sidecars arrive in ~100ms while a remote 302 stream needs seconds to reach
        // MPV_EVENT_FILE_LOADED; adding right after open() is that race window.
        #expect(engine.addExternalSubtitle(path: sidecar.path, select: true))
        #expect(engine.addExternalSubtitle(path: sidecar.path, select: true))
        // Both calls landed before FILE_LOADED and must collapse into one queued entry
        // (the duplicate path is deduped, so a bypassed queue would report 0 here).
        #expect(engine.pendingExternalSubtitleCount == 1)

        let mounted = await waitFor(timeoutSeconds: 5.0) {
            engine.snapshot.tracks.contains { track in
                track.kind == .subtitle
                    && (track.externalFilename?.hasSuffix("sidecar.srt") ?? false)
            }
        }
        #expect(mounted, "external subtitle queue was dropped instead of flushed on FILE_LOADED")
        #expect(engine.pendingExternalSubtitleCount == 0)
    }

    // MARK: - Audio output diagnostics timing

    /// #37 field regression: `aid=1` arrives about 29 ms after `PlaybackInfo`, before libmpv's
    /// CoreAudio driver finishes opening. The old code queried `current-ao` once at that moment
    /// and permanently logged `Audio output ready: ao=unavailable aid=1 ...`.
    @Test("Audio output ready waits for current-ao instead of locking ao=unavailable")
    func audioOutputReadyWaitsForCurrentAO() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.learningMode = false

        let vm = makeViewModel(state: state)
        vm.start(window: nil)
        vm.loadItem(QueueItem(
            key: "test-audio-diag",
            title: "Movie",
            target: StreamTarget(),
            sourceId: "ephemeral-audio",
            remoteItemId: "7584",
            entryKind: "movie",
            sourceType: SourceKind.local.wire
        ))

        let audio = MPVTrack(id: 1, kind: .audio, title: "AC3", lang: "eng", codec: "ac3", isSelected: true)

        // Fast start: the track is reported while `current-ao` is still empty.
        vm.handleSnapshot(MPVPlaybackSnapshot(
            isPlaying: true,
            isPaused: false,
            duration: 600,
            audioTrackId: 1,
            tracks: [audio]
        ))
        var log = logContents(state)
        #expect(!log.contains("Audio output ready"), "logged before the driver opened:\n\(log)")
        #expect(!log.contains("ao=unavailable"))

        // Driver opens a few frames later; this is the line that must be recorded.
        vm.handleSnapshot(MPVPlaybackSnapshot(
            isPlaying: true,
            isPaused: false,
            duration: 600,
            audioTrackId: 1,
            tracks: [audio],
            currentAudioOutput: "coreaudio"
        ))
        log = logContents(state)
        #expect(occurrences(of: "Audio output ready: ao=coreaudio aid=1 codec=ac3 volume=100", in: log) == 1)

        // Repeated snapshots must not repeat the line.
        vm.handleSnapshot(MPVPlaybackSnapshot(
            isPlaying: true,
            isPaused: false,
            duration: 600,
            volume: 80,
            audioTrackId: 1,
            tracks: [audio],
            currentAudioOutput: "coreaudio"
        ))
        vm.handleSnapshot(MPVPlaybackSnapshot(
            isPlaying: true,
            isPaused: false,
            duration: 600,
            audioTrackId: 1,
            tracks: [audio],
            currentAudioOutput: "coreaudio"
        ))
        log = logContents(state)
        #expect(occurrences(of: "Audio output ready:", in: log) == 1)
        await vm.teardown()
    }

    /// If `current-ao` never arrives while playback is actually advancing, warn once — but keep
    /// the `ready` slot open so a late driver still produces the real line.
    @Test("Missing current-ao warns once and still logs ready when the driver arrives")
    func missingCurrentAOWarnsOnceThenLogsReady() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.learningMode = false

        let vm = makeViewModel(state: state)
        vm.start(window: nil)
        vm.loadItem(QueueItem(
            key: "test-audio-diag-warn",
            title: "Movie",
            target: StreamTarget(),
            sourceId: "ephemeral-audio-warn",
            remoteItemId: "7584",
            entryKind: "movie",
            sourceType: SourceKind.local.wire
        ))
        vm.timeline.positionSec = 2.0

        let audio = MPVTrack(id: 1, kind: .audio, title: "AC3", lang: "eng", codec: "ac3", isSelected: true)
        let noDriver = MPVPlaybackSnapshot(
            isPlaying: true,
            isPaused: false,
            duration: 600,
            audioTrackId: 1,
            tracks: [audio]
        )
        vm.handleSnapshot(noDriver)
        vm.handleSnapshot(noDriver)

        var log = logContents(state)
        #expect(occurrences(of: "Audio output still unavailable after playback started: aid=1 codec=ac3", in: log) == 1)
        #expect(occurrences(of: "Audio output ready:", in: log) == 0)

        vm.handleSnapshot(MPVPlaybackSnapshot(
            isPlaying: true,
            isPaused: false,
            duration: 600,
            audioTrackId: 1,
            tracks: [audio],
            currentAudioOutput: "coreaudio"
        ))
        log = logContents(state)
        #expect(occurrences(of: "Audio output ready: ao=coreaudio aid=1 codec=ac3 volume=100", in: log) == 1)
        #expect(occurrences(of: "Audio output still unavailable after playback started:", in: log) == 1)
        await vm.teardown()
    }

    /// Flushes the state log and returns every line written so far.
    private func logContents(_ state: AppState) -> String {
        state.log.flush()
        return state.log.sink.listLogs()
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .joined(separator: "\n")
    }

    private func occurrences(of needle: String, in haystack: String) -> Int {
        haystack.components(separatedBy: needle).count - 1
    }

    /// Writes a minimal one-second 320x240 H.264 MP4 so a real demuxer reaches FILE_LOADED.
    private func makeTinyMP4(in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent("tiny.mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let width = 320
        let height = 240
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
            ]
        )
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let fps: Int32 = 10
        for frame in 0..<10 {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.005)
            }
            var buffer: CVPixelBuffer?
            if let pool = adaptor.pixelBufferPool {
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
            }
            guard let pixelBuffer = buffer else { continue }
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                for y in 0..<height {
                    let row = ptr + y * bytesPerRow
                    for x in 0..<width {
                        row[x * 4 + 0] = 255
                        row[x * 4 + 1] = UInt8((frame * 20) % 256)
                        row[x * 4 + 2] = 64
                        row[x * 4 + 3] = 200
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps))
        }
        input.markAsFinished()
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        if let error = writer.error { throw error }
        return url
    }

    /// Drains the engine's initial empty snapshot buffered synchronously by
    /// `MPVPlayerEngine.snapshotStream()` so `snapTask` cannot overwrite a subsequent
    /// synthetic `vm.handleSnapshot(...)` on the next MainActor turn.
    private func drainInitialSnapshot(_ vm: PlayerViewModel) async {
        vm.selectedSubtitleTrackId = -1
        let drained = await waitFor(timeoutSeconds: 2.0) {
            vm.selectedSubtitleTrackId == nil
        }
        #expect(drained)
        // Let libmpv's one-time initial property-change burst settle.
        try? await Task.sleep(nanoseconds: 50_000_000)
    }

    private func waitFor(
        timeoutSeconds: TimeInterval = 2.0,
        condition: () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }
}

/// Records every outgoing request so tests can assert the headers that reached the network.
private final class RecordingHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [HTTPRequest] = []
    private let body: Data

    init(body: Data) {
        self.body = body
    }

    var requests: [HTTPRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { recorded.append(request) }
        return HTTPResponse(statusCode: 200, headers: [:], body: body)
    }
}
