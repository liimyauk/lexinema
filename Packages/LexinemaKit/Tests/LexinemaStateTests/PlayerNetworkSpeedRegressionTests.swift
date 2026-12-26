import Foundation
import LexinemaCore
import LexinemaPlayback
import LexinemaState
@testable import LexinemaUI
import Testing

@Suite("Player Network Speed Display Regression Tests")
@MainActor
struct PlayerNetworkSpeedRegressionTests {
    private final class MutableClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: TimeInterval

        init(_ start: TimeInterval = 100.0) {
            self.current = start
        }

        func now() -> TimeInterval {
            lock.withLock { current }
        }

        func advance(by delta: TimeInterval) {
            lock.withLock { current += delta }
        }
    }

    /// `SettingsStore.init` does not read `MemoryPrefsBackend` until `await store.load()`,
    /// so `AppState.init` → `SettingsModel.init` resets the process-global L10n language
    /// to `.system` (`.simplifiedChinese`). Save/restore `S.currentLanguage` synchronously
    /// around `try AppState(...)` with no `await` in between to avoid racing parallel suites
    /// such as `SettingsModelTests`.
    private func stablePrefs() -> MemoryPrefsBackend {
        let wire = S.currentLanguage == .english
            ? AppLanguage.english.wire
            : AppLanguage.simplifiedChinese.wire
        return MemoryPrefsBackend([SettingsStore.keyLanguage: wire])
    }

    private func makeState() throws -> (AppState, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-network-speed-\(UUID().uuidString)", isDirectory: true)
        let previousLanguage = S.currentLanguage
        let state = try AppState(
            supportDirectoryOverride: dir,
            prefsBackend: stablePrefs(),
            keychainBackend: MemoryKeychainBackend(),
            windowHost: RecordingWindowHost()
        )
        // Never leave the process-global L10n language switched by this suite.
        S.useLanguage(previousLanguage)
        return (state, dir)
    }

    private func makeRemoteItem(key: String = "remote-speed-test") -> QueueItem {
        QueueItem(
            key: key,
            title: "Remote Movie",
            target: StreamTarget(url: "https://media.example.invalid/stream.mkv"),
            entryKind: "movie",
            sourceType: SourceKind.local.wire
        )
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

    @Test("Toggling topBarVisible preserves existing valid network speed")
    func topBarTogglePreservesSpeed() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.showNetworkSpeed = true
        state.settings.cacheMode = .off
        let item = makeRemoteItem()
        state.playbackQueue.playSingle(item, openWindow: false)

        let vm = PlayerViewModel(appState: state, autoCreateEngine: false)
        vm.openResolvedTarget(item: item, target: item.target, startSeconds: nil, userAgent: nil)
        vm.timeline.networkSpeedBytesPerSec = 4_194_304

        vm.topBarVisible = false
        #expect(vm.timeline.networkSpeedBytesPerSec == 4_194_304)

        vm.topBarVisible = true
        #expect(vm.timeline.networkSpeedBytesPerSec == 4_194_304)

        vm.showDetailsPanel = true
        #expect(vm.timeline.networkSpeedBytesPerSec == 4_194_304)
        #expect(vm.detailsSnapshot.cacheSpeedBytesPerSec == 4_194_304)

        await vm.teardown()
    }

    @Test("Cache proxy reports speed on the first 1s sample and resets after >3s gap")
    func cacheProxyFirstSampleAndStaleGapReset() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.showNetworkSpeed = true
        state.settings.cacheMode = .off
        let item = makeRemoteItem()
        state.playbackQueue.playSingle(item, openWindow: false)

        let clock = MutableClock(100.0)
        var fetched: Int64 = 0
        let vm = PlayerViewModel(
            appState: state,
            autoCreateEngine: false,
            nowProvider: { clock.now() }
        )
        vm.openResolvedTarget(item: item, target: item.target, startSeconds: nil, userAgent: nil)
        vm.cachedFetchedBytesProvider = { fetched }
        vm.throughCache = true
        // Anchors baseline at t=100.0, bytes=0.
        vm.resetNetworkSpeedSampleWindow()
        #expect(vm.timeline.networkSpeedBytesPerSec == 0)

        // First 1.0s sample must immediately emit exact speed (no waiting for second 2).
        clock.advance(by: 1.0)
        fetched = 5_000_000
        vm.updateNetworkSpeedSample()
        #expect(vm.timeline.networkSpeedBytesPerSec == 5_000_000)

        // Simulate hiding the top bar while playback continues: sampling still advances.
        vm.topBarVisible = false
        clock.advance(by: 1.0)
        fetched = 12_000_000
        vm.updateNetworkSpeedSample()
        #expect(vm.timeline.networkSpeedBytesPerSec == 6_000_000)

        // Simulate >3s pause/idle gap: must NOT divide delta by the long elapsed window.
        clock.advance(by: 10.0)
        fetched = 13_000_000
        vm.updateNetworkSpeedSample()
        #expect(vm.timeline.networkSpeedBytesPerSec == 0)

        // Next 1.0s sample after re-anchoring must accurately reflect only the new window.
        clock.advance(by: 1.0)
        fetched = 15_000_000
        vm.updateNetworkSpeedSample()
        #expect(vm.timeline.networkSpeedBytesPerSec == 2_000_000)

        await vm.teardown()
    }

    @Test("Details panel samples speed even when top-bar showNetworkSpeed is off")
    func detailsPanelDecoupledFromTopBarToggle() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.showNetworkSpeed = false
        state.settings.cacheMode = .off
        let item = makeRemoteItem()
        state.playbackQueue.playSingle(item, openWindow: false)

        let clock = MutableClock(200.0)
        var fetched: Int64 = 1_000_000
        let vm = PlayerViewModel(
            appState: state,
            autoCreateEngine: false,
            nowProvider: { clock.now() }
        )
        vm.openResolvedTarget(item: item, target: item.target, startSeconds: nil, userAgent: nil)
        vm.cachedFetchedBytesProvider = { fetched }
        vm.throughCache = true
        vm.resetNetworkSpeedSampleWindow()

        // With both top-bar setting and details panel off, no sampling happens.
        clock.advance(by: 1.0)
        fetched = 3_000_000
        vm.updateNetworkSpeedSample()
        #expect(vm.timeline.networkSpeedBytesPerSec == 0)
        #expect(vm.detailsSnapshot.cacheSpeedBytesPerSec == 0)

        // Turning on Shift+V details panel enables sampling and syncs cacheSpeedBytesPerSec.
        // Baseline stayed at (t=200.0, bytes=1_000_000); 4 MB over 2.0s => 2 MB/s.
        vm.showDetailsPanel = true
        clock.advance(by: 1.0)
        fetched = 5_000_000
        vm.updateNetworkSpeedSample()
        #expect(vm.timeline.networkSpeedBytesPerSec == 2_000_000)
        #expect(vm.detailsSnapshot.cacheSpeedBytesPerSec == 2_000_000)

        // Next 1.0s tick adds 4 MB/s into the window => average 3 MB/s.
        clock.advance(by: 1.0)
        fetched = 9_000_000
        vm.updateNetworkSpeedSample()
        #expect(vm.timeline.networkSpeedBytesPerSec == 3_000_000)
        #expect(vm.detailsSnapshot.cacheSpeedBytesPerSec == 3_000_000)

        await vm.teardown()
    }

    @Test("Buffering starts sampling task and stops immediately on exit, hide, pause, or teardown")
    func bufferingTaskLifecycle() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.showNetworkSpeed = true
        state.settings.cacheMode = .off
        let item = makeRemoteItem()
        state.playbackQueue.playSingle(item, openWindow: false)

        let clock = MutableClock(300.0)
        var fetched: Int64 = 0
        let vm = PlayerViewModel(
            appState: state,
            autoCreateEngine: false,
            nowProvider: { clock.now() }
        )
        vm.openResolvedTarget(item: item, target: item.target, startSeconds: nil, userAgent: nil)
        vm.cachedFetchedBytesProvider = { fetched }
        vm.bufferingSpeedSampleIntervalNs = 20_000_000
        vm.throughCache = true
        vm.resetNetworkSpeedSampleWindow()

        // Enter buffering: task starts and samples while playback position is frozen.
        vm.handleSnapshot(MPVPlaybackSnapshot(isPlaying: true, isPaused: false, isBuffering: true))
        #expect(vm.isBufferingSpeedSamplingActive == true)

        clock.advance(by: 1.0)
        fetched = 4_000_000
        let sampled = await waitFor(timeoutSeconds: 1.0) {
            vm.timeline.networkSpeedBytesPerSec == 4_000_000
        }
        #expect(sampled)

        // Exit buffering: task stops immediately.
        vm.handleSnapshot(MPVPlaybackSnapshot(isPlaying: true, isPaused: false, isBuffering: false))
        #expect(vm.isBufferingSpeedSamplingActive == false)

        // Pause without buffering: no task runs and stale speed is cleared.
        vm.handleSnapshot(MPVPlaybackSnapshot(isPlaying: true, isPaused: true, isBuffering: false))
        #expect(vm.isBufferingSpeedSamplingActive == false)
        #expect(vm.timeline.networkSpeedBytesPerSec == 0)

        // Re-enter buffering, then hide window: task stops immediately.
        vm.handleSnapshot(MPVPlaybackSnapshot(isPlaying: true, isPaused: false, isBuffering: true))
        #expect(vm.isBufferingSpeedSamplingActive == true)
        vm.setWindowVisible(false)
        #expect(vm.isBufferingSpeedSamplingActive == false)

        // Re-show window and tear down: task stops and never restarts.
        vm.setWindowVisible(true)
        #expect(vm.isBufferingSpeedSamplingActive == true)
        await vm.teardown()
        #expect(vm.isBufferingSpeedSamplingActive == false)
    }

    @Test("Direct libmpv stream skips sampling while chrome is hidden and updates immediately on reveal")
    func directStreamSkipsWhenHiddenAndSamplesOnBuffering() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.showNetworkSpeed = true
        state.settings.cacheMode = .off
        let item = makeRemoteItem()
        state.playbackQueue.playSingle(item, openWindow: false)

        let clock = MutableClock(400.0)
        let vm = PlayerViewModel(
            appState: state,
            autoCreateEngine: false,
            nowProvider: { clock.now() }
        )
        vm.openResolvedTarget(item: item, target: item.target, startSeconds: nil, userAgent: nil)
        vm.throughCache = false
        vm.topBarVisible = false
        vm.showDetailsPanel = false
        vm.isBuffering = false

        // With chrome hidden and not buffering, direct stream path must return cleanly.
        vm.updateNetworkSpeedSample()
        #expect(vm.timeline.networkSpeedBytesPerSec == 0)

        // When showNetworkSpeed is off and showDetailsPanel is on, buffering task still runs.
        state.settings.showNetworkSpeed = false
        vm.isBuffering = true
        #expect(vm.isBufferingSpeedSamplingActive == false)
        vm.showDetailsPanel = true
        #expect(vm.isBufferingSpeedSamplingActive == true)

        await vm.teardown()
    }

    @Test("Lazy Emby item with nil currentItem.target.url activates remote speed sampling after openResolvedTarget")
    func lazyEmbyItemActivatesRemoteSpeedSampling() async throws {
        let (state, dir) = try makeState()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.settings.showNetworkSpeed = true
        state.settings.cacheMode = .off

        // Mirrors ServerItemPlaybackHelper.buildLocalQueueItem / lazy catalog Emby item.
        let lazyItem = QueueItem(
            key: "emby-lazy-7584",
            title: "Emby Lazy Movie",
            target: StreamTarget(),
            sourceId: "emby-unregistered",
            remoteItemId: "7584",
            entryKind: "movie",
            sourceType: SourceKind.emby.wire
        )
        state.playbackQueue.playSingle(lazyItem, openWindow: false)

        let clock = MutableClock(500.0)
        var fetched: Int64 = 0
        let vm = PlayerViewModel(
            appState: state,
            autoCreateEngine: false,
            nowProvider: { clock.now() }
        )
        vm.cachedFetchedBytesProvider = { fetched }

        vm.loadItem(lazyItem)
        #expect(vm.currentItem?.target.url == nil)
        #expect(vm.isRemoteStream == true)
        #expect(vm.detailsSnapshot.isRemote == true)

        let resolvedTarget = StreamTarget(url: "https://emby.example.invalid/Videos/7584/stream.mkv")
        vm.openResolvedTarget(item: lazyItem, target: resolvedTarget, startSeconds: nil, userAgent: nil)
        #expect(vm.currentItem?.target.url == nil)
        #expect(vm.isRemoteStream == true)
        #expect(vm.detailsSnapshot.isRemote == true)
        #expect(vm.detailsSnapshot.fileExtension == "mkv")

        vm.throughCache = true
        vm.showDetailsPanel = true
        vm.resetNetworkSpeedSampleWindow()
        clock.advance(by: 1.0)
        fetched = 6_000_000
        vm.updateNetworkSpeedSample()
        #expect(vm.timeline.networkSpeedBytesPerSec == 6_000_000)
        #expect(vm.detailsSnapshot.cacheSpeedBytesPerSec == 6_000_000)

        await vm.teardown()
        #expect(vm.isRemoteStream == false)
    }
}
