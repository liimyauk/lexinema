import CoreGraphics
import Foundation
import LexinemaCore
import XCTest
@testable import LexinemaPlayback

private actor MockReportingGateway: PlaybackReportingGateway {
    struct Call: Equatable {
        let kind: String
        let itemId: String
        let positionTicks: Int?
        let durationTicks: Int?
        let isPaused: Bool?
        let playSessionId: String?
    }

    var calls: [Call] = []
    var shouldThrow = false

    func setThrow(_ value: Bool) { shouldThrow = value }

    func reportStart(itemId: String, positionTicks: Int?, playSessionId: String?) async throws {
        calls.append(Call(kind: "start", itemId: itemId, positionTicks: positionTicks, durationTicks: nil, isPaused: nil, playSessionId: playSessionId))
        if shouldThrow { throw URLError(.notConnectedToInternet) }
    }

    func reportProgress(itemId: String, positionTicks: Int?, durationTicks: Int?, isPaused: Bool, playSessionId: String?) async throws {
        calls.append(Call(kind: "progress", itemId: itemId, positionTicks: positionTicks, durationTicks: durationTicks, isPaused: isPaused, playSessionId: playSessionId))
        if shouldThrow { throw URLError(.notConnectedToInternet) }
    }

    func reportStopped(itemId: String, positionTicks: Int?, playSessionId: String?) async throws {
        calls.append(Call(kind: "stopped", itemId: itemId, positionTicks: positionTicks, durationTicks: nil, isPaused: nil, playSessionId: playSessionId))
        if shouldThrow { throw URLError(.notConnectedToInternet) }
    }
}

private final class FakeNowPlayingBackend: NowPlayingBackend, @unchecked Sendable {
    private let lock = NSLock()
    var handlers: NowPlayingHandlers?
    var lastMetadata: NowPlayingMetadata?
    var clearCount = 0
    var commandsRemoved = false

    func installCommands(handlers: NowPlayingHandlers) {
        lock.withLock { self.handlers = handlers }
    }

    func removeCommands() {
        lock.withLock {
            commandsRemoved = true
            handlers = nil
        }
    }

    func update(metadata: NowPlayingMetadata) {
        lock.withLock { lastMetadata = metadata }
    }

    func clear() {
        lock.withLock {
            clearCount += 1
            lastMetadata = nil
        }
    }
}

private final class AtomicInt64: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Int64
    init(_ value: Int64) { self._value = value }
    var value: Int64 {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

final class ControlsAndNowPlayingTests: XCTestCase {
    // MARK: - SubtitlePreference

    func testSubtitlePreferenceFamilyScriptAndTitleMatching() {
        XCTAssertEqual(SubtitlePreference.languageFamily("zh_Hans_CN"), "zh")
        XCTAssertEqual(SubtitlePreference.languageFamily("chi"), "zh")
        XCTAssertEqual(SubtitlePreference.languageFamily("eng"), "en")
        XCTAssertEqual(SubtitlePreference.languageFamily("jpn"), "ja")
        XCTAssertEqual(SubtitlePreference.languageScript("zh-CN"), "hans")
        XCTAssertEqual(SubtitlePreference.languageScript("zh-Hant-HK"), "hant")
        XCTAssertNil(SubtitlePreference.languageScript("en-US"))

        let tracks = [
            MPVTrack(id: 0, kind: .subtitle, title: "Off"),
            MPVTrack(id: 1, kind: .subtitle, title: "Traditional", lang: "zh-Hant"),
            MPVTrack(id: 2, kind: .subtitle, title: "Simplified", lang: "zh-Hans"),
            MPVTrack(id: 3, kind: .subtitle, title: "Japanese Sub"),
        ]
        let real = SubtitlePreference.realSubtitleTracks(from: tracks)
        XCTAssertEqual(real.count, 3)

        let pickedHans = SubtitlePreference.pickSubtitleTrack(tracks: real, preferred: .simplifiedChinese)
        XCTAssertEqual(pickedHans?.track.id, 2)
        XCTAssertEqual(pickedHans?.ordinal, 1)

        let pickedHant = SubtitlePreference.pickSubtitleTrack(tracks: real, preferred: .traditionalChinese)
        XCTAssertEqual(pickedHant?.track.id, 1)
        XCTAssertEqual(pickedHant?.ordinal, 0)

        let pickedJa = SubtitlePreference.pickSubtitleTrack(tracks: real, preferred: .japanese)
        XCTAssertEqual(pickedJa?.track.id, 3)

        XCTAssertNil(SubtitlePreference.pickSubtitleTrack(tracks: real, preferred: .auto))
    }

    // MARK: - SentenceNavigation

    func testSentenceNavigationTargets() {
        let cues = [
            SubtitleCue(startMs: 2000, endMs: 4000, text: "One"),
            SubtitleCue(startMs: 6000, endMs: 8000, text: "Two"),
            SubtitleCue(startMs: 12000, endMs: 14000, text: "Three"),
        ]

        XCTAssertNil(SentenceNavigation.previousTarget(cues: cues, position: 1.0))
        XCTAssertEqual(SentenceNavigation.nextTarget(cues: cues, position: 1.0), 2.0)

        // Inside cue 2 before threshold -> previous cue 1
        XCTAssertEqual(SentenceNavigation.previousTarget(cues: cues, position: 6.5), 2.0)
        // Inside cue 2 past threshold -> replay cue 2
        XCTAssertEqual(SentenceNavigation.previousTarget(cues: cues, position: 7.5), 6.0)
        // In gap after cue 2 -> replay cue 2
        XCTAssertEqual(SentenceNavigation.previousTarget(cues: cues, position: 9.0), 6.0)
        XCTAssertEqual(SentenceNavigation.repeatCurrentTarget(cues: cues, position: 9.0), 6.0)
        // At last cue -> next is nil
        XCTAssertNil(SentenceNavigation.nextTarget(cues: cues, position: 12.5))
    }

    // MARK: - VolumeModel

    func testVolumeModelEffectiveBoostAndMuteMemory() {
        XCTAssertEqual(VolumeModel.effectiveVolume(base: 80, boostPercent: 0, muted: false), 80)
        XCTAssertEqual(VolumeModel.effectiveVolume(base: 75, boostPercent: 100, muted: false), 150)
        XCTAssertEqual(VolumeModel.effectiveVolume(base: 75, boostPercent: 100, muted: true), 0)

        XCTAssertEqual(VolumeModel.baseVolumeFromMpv(mpvVolume: 65, boostPercent: 0, muted: false), 65)
        XCTAssertNil(VolumeModel.baseVolumeFromMpv(mpvVolume: 150, boostPercent: 50, muted: false))
        XCTAssertNil(VolumeModel.baseVolumeFromMpv(mpvVolume: 0, boostPercent: 0, muted: true))

        let mutedFrom70 = VolumeModel.toggleMute(muted: false, currentBase: 70, previousBase: 100)
        XCTAssertEqual(mutedFrom70.base, 70)
        XCTAssertTrue(mutedFrom70.muted)

        let mutedFrom0 = VolumeModel.toggleMute(muted: false, currentBase: 0, previousBase: 50)
        XCTAssertEqual(mutedFrom0.base, 100)
        XCTAssertTrue(mutedFrom0.muted)

        let unmuted = VolumeModel.toggleMute(muted: true, currentBase: 0, previousBase: 70)
        XCTAssertEqual(unmuted.base, 70)
        XCTAssertFalse(unmuted.muted)
    }

    // MARK: - VideoFit

    func testVideoFitLayerFrames() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let containWide = VideoFit.contain.layerFrame(in: bounds, videoAspectRatio: 2.0)
        XCTAssertEqual(containWide.width, 1000, accuracy: 0.5)
        XCTAssertEqual(containWide.height, 500, accuracy: 0.5)
        XCTAssertEqual(containWide.origin.y, 250, accuracy: 0.5)

        let coverWide = VideoFit.cover.layerFrame(in: bounds, videoAspectRatio: 2.0)
        XCTAssertEqual(coverWide.width, 2000, accuracy: 0.5)
        XCTAssertEqual(coverWide.height, 1000, accuracy: 0.5)

        XCTAssertEqual(VideoFit.fill.layerFrame(in: bounds, videoAspectRatio: 2.0), bounds)
        XCTAssertEqual(VideoFit.fromWire("stretch"), .fill)

        let r16x9 = VideoFit.ratio16x9.layerFrame(in: bounds, videoAspectRatio: 1.0)
        XCTAssertEqual(r16x9.width / r16x9.height, 16.0 / 9.0, accuracy: 0.01)

        let r4x3 = VideoFit.ratio4x3.layerFrame(in: bounds, videoAspectRatio: 1.0)
        XCTAssertEqual(r4x3.width / r4x3.height, 4.0 / 3.0, accuracy: 0.01)
    }

    // MARK: - NetworkSpeed

    func testNetworkSpeedSlidingWindowAndFormatting() {
        var speed = NetworkSpeed(windowSize: 3)
        XCTAssertEqual(speed.format(), "0 B/s")
        speed.add(1024)
        speed.add(2048)
        speed.add(3072)
        XCTAssertEqual(speed.bytesPerSecond, 2048, accuracy: 0.1)
        XCTAssertEqual(speed.format(), "2.00 KB/s")
        speed.add(4096) // drops 1024
        XCTAssertEqual(speed.bytesPerSecond, 3072, accuracy: 0.1)
        speed.clear()
        XCTAssertEqual(speed.bytesPerSecond, 0)
        XCTAssertEqual(NetworkSpeed.formatBytesPerSecond(-10), "0 B/s")
        XCTAssertEqual(NetworkSpeed.formatBytesPerSecond(.nan), "0 B/s")
        XCTAssertEqual(NetworkSpeed.formatBytesPerSecond(12.5 * 1024 * 1024), "12.5 MB/s")
    }

    // MARK: - PlaybackDetails

    func testPlaybackDetailsFormatting() {
        let snap = PlaybackDetailsSnapshot(
            protocolName: "https",
            fileExtension: "mkv",
            throughCache: true,
            isRemote: true,
            fileFormat: "matroska,webm",
            fileSizeBytes: 500 * 1024 * 1024,
            durationSec: 1000,
            videoFormat: "hevc",
            width: 3840,
            height: 2160,
            fps: 23.976,
            pixelFormat: "videotoolbox",
            hwPixelFormat: "p010",
            hwdecCurrent: "videotoolbox",
            gamma: "pq",
            primaries: "bt.2020",
            colormatrix: "bt.2020-ncl",
            audioCodec: "eac3",
            audioChannels: "5.1",
            audioSampleRate: 48000,
            cacheDurationSec: 15.2,
            cacheSpeedBytesPerSec: 2 * 1024 * 1024
        )
        XCTAssertEqual(snap.formatContainer(), "mkv")
        XCTAssertEqual(snap.formatVideoCodec(), "HEVC (H.265)")
        XCTAssertEqual(snap.formatBitDepth(), "10-bit")
        XCTAssertEqual(snap.formatVideoRange(), "HDR10 · BT.2020")
        XCTAssertEqual(snap.formatFps(), "23.98 fps")
        XCTAssertEqual(snap.formatAudio(), "EAC3 · 5.1 · 48 kHz")
        XCTAssertTrue(snap.formatDecoder(zh: false).contains("VideoToolbox"))
        XCTAssertTrue(snap.formatProtocol(zh: false).contains("cached"))
        XCTAssertEqual(snap.buildRows().count, 13)
        XCTAssertEqual(PlaybackDetailsSnapshot.extensionOf(StreamTarget(url: "https://host/a/b.MKV?sig=1")), "mkv")
        XCTAssertEqual(PlaybackDetailsSnapshot.protocolOf(QueueItem(key: "k", title: "t", target: StreamTarget(localPath: "/tmp/a.mp4"))), "file")
    }

    // MARK: - PlaybackPlaylist & EpisodeNeighbour

    func testPlaybackPlaylistModes() {
        XCTAssertEqual(PlaybackPlaylist.loopMode(for: .sequential), .none)
        XCTAssertEqual(PlaybackPlaylist.loopMode(for: .listLoop), .loop)
        XCTAssertEqual(PlaybackPlaylist.loopMode(for: .singleLoop), .single)
        XCTAssertEqual(PlaybackPlaylist.loopMode(for: .singleOnce), .none)

        let single = PlaybackPlaylist.playlistIndices(length: 4, index: 2, mode: .singleOnce)
        XCTAssertEqual(single, [2])
        XCTAssertEqual(PlaybackPlaylist.playlistStartIndex(index: 2, mode: .singleOnce), 0)
        XCTAssertEqual(PlaybackPlaylist.queueIndex(for: 0, in: single, fallback: 0), 2)

        XCTAssertEqual(PlaybackPlaylist.nextIndexOnCompletion(length: 3, currentIndex: 2, mode: .sequential), nil)
        XCTAssertEqual(PlaybackPlaylist.nextIndexOnCompletion(length: 3, currentIndex: 2, mode: .listLoop), 0)
        XCTAssertEqual(PlaybackPlaylist.nextIndexOnCompletion(length: 3, currentIndex: 1, mode: .singleLoop), 1)
        XCTAssertEqual(PlaybackPlaylist.nextIndexOnCompletion(length: 3, currentIndex: 1, mode: .singleOnce), nil)
    }

    func testEpisodeNeighbourLookup() {
        let queue = [
            QueueItem(key: "1", title: "S1E1", target: StreamTarget(localPath: "/1"), seriesId: "A", episodeNumber: 1),
            QueueItem(key: "2", title: "Other", target: StreamTarget(localPath: "/x"), seriesId: "B", episodeNumber: 2),
            QueueItem(key: "3", title: "S1E2", target: StreamTarget(localPath: "/2"), seriesId: "A", episodeNumber: 2),
            QueueItem(key: "4", title: "Local", target: StreamTarget(localPath: "/l")),
        ]
        XCTAssertEqual(EpisodeNeighbour.nextIndex(in: queue, from: 0), 2)
        XCTAssertEqual(EpisodeNeighbour.previousIndex(in: queue, from: 2), 0)
        XCTAssertNil(EpisodeNeighbour.nextIndex(in: queue, from: 2))
        // Missing metadata falls back to adjacent queue entry
        XCTAssertEqual(EpisodeNeighbour.previousIndex(in: queue, from: 3), 2)
    }

    // MARK: - PlaybackReporter

    func testPlaybackReporterLifecycleThrottlingAndErrorSwallowing() async {
        XCTAssertEqual(PlaybackReporter.ticks(of: 1.5), 15_000_000)
        let gw = MockReportingGateway()
        XCTAssertNil(PlaybackReporter.tryCreate(gateway: gw, remoteItemId: ""))

        let clock = AtomicInt64(1_000)
        let reporter = PlaybackReporter(gateway: gw, itemId: "item-1", playSessionId: "sess-1", nowMs: { clock.value })

        await reporter.start(resumeAt: 10.0)
        await reporter.tick(position: 10.0, duration: 100.0, paused: false)
        await reporter.waitForIdle()
        // Within 10s -> throttled
        clock.value = 5_000
        await reporter.tick(position: 14.0, duration: 100.0, paused: false)
        await reporter.waitForIdle()
        // Pause toggle -> immediate report
        await reporter.tick(position: 14.0, duration: 100.0, paused: true)
        await reporter.waitForIdle()
        // Advance past 10s -> due again
        clock.value = 16_000
        await reporter.tick(position: 14.0, duration: 100.0, paused: true)
        await reporter.waitForIdle()
        // Network error must be swallowed on stop
        await gw.setThrow(true)
        await reporter.stop(position: 14.0)

        let calls = await gw.calls
        XCTAssertEqual(calls.map(\.kind), ["start", "progress", "progress", "progress", "stopped"])
        XCTAssertEqual(calls.first?.playSessionId, "sess-1")
        XCTAssertEqual(calls.last?.playSessionId, "sess-1")
        XCTAssertEqual(calls[2].isPaused, true)
    }

    // MARK: - NowPlayingService

    func testNowPlayingServiceAttachUpdateAndDetach() {
        let backend = FakeNowPlayingBackend()
        let service = NowPlayingService(backend: backend)
        let played = AtomicInt64(0)

        service.attach(handlers: NowPlayingHandlers(onPlay: { played.value += 1 }))
        backend.handlers?.onPlay?()
        XCTAssertEqual(played.value, 1)

        let meta = NowPlayingMetadata(title: "Inception", subtitle: "2010", duration: 8880, position: 120, rate: 1.0, isPlaying: true)
        service.update(meta)
        XCTAssertEqual(backend.lastMetadata, meta)

        service.detach()
        XCTAssertTrue(backend.commandsRemoved)
        XCTAssertNil(backend.lastMetadata)
        XCTAssertEqual(backend.clearCount, 1)
    }
}
