import AppKit
import Foundation
import LexinemaCore
import LexinemaDanmaku
import LexinemaDatabase
import LexinemaLearning
import LexinemaPlayback
import LexinemaState
import LexinemaUI
import Testing

// MARK: - Test Support Helpers

@MainActor
private func makeTestAppState() throws -> (AppState, URL, RecordingWindowHost) {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("lexinema-phase6-\(UUID().uuidString)", isDirectory: true)
    let host = RecordingWindowHost()
    let state = try AppState(
        supportDirectoryOverride: dir,
        prefsBackend: MemoryPrefsBackend(),
        keychainBackend: MemoryKeychainBackend(),
        windowHost: host
    )
    return (state, dir, host)
}

@MainActor
private func waitUntil(
    timeoutSeconds: TimeInterval = 2.0,
    condition: () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return condition()
}

@MainActor
private func seedDictionaryEntry(in state: AppState, word: String, meaning: String) {
    let entry = DictionaryEntry(
        word: word,
        pronunciation: "həˈloʊ",
        phonetics: [
            DictionaryPhonetic(label: "英", value: "həˈləʊ"),
            DictionaryPhonetic(label: "美", value: "həˈloʊ"),
        ],
        definitions: [DictionaryDefinition(pos: "int.", meanings: [meaning])],
        examples: [DictionaryExample(text: "Hello there, friend!", translation: "你好，朋友！")]
    )
    let nowMs = Int((Date().timeIntervalSince1970 * 1000.0).rounded())
    state.learningCache.putDictionaryEntry(
        cacheKey: DictionaryService.cacheKey(for: word),
        entryJson: entry.encode(),
        fetchedAtMs: nowMs
    )
}

// MARK: - 1. SegmentSkipStateMachine Tests

@Suite("Player SegmentSkipStateMachine Tests")
struct PlayerSegmentSkipStateMachineTests {
    private let intro = MediaSegment(type: "intro", startMs: 10_000, endMs: 90_000, origin: .server)
    private let outro = MediaSegment(type: "outro", startMs: 1_200_000, endMs: 1_290_000, origin: .server)

    private var segments: SegmentQueryResult {
        SegmentQueryResult(segments: [intro, outro])
    }

    @Test("Never mode produces no skip UI")
    func neverModeDoesNothing() {
        var sm = PlayerSegmentSkipStateMachine()
        let action = sm.evaluate(positionMs: 15_000, result: segments, introMode: .never, outroMode: .never, now: 100)
        #expect(action == .none)
        let outroAction = sm.evaluate(positionMs: 1_210_000, result: segments, introMode: .never, outroMode: .never, now: 101)
        #expect(outroAction == .none)
    }

    @Test("Ask and detect modes always show button without skipping")
    func askAndDetectShowButton() {
        var sm = PlayerSegmentSkipStateMachine()
        #expect(sm.evaluate(positionMs: 12_000, result: segments, introMode: .ask, outroMode: .detect, now: 10) == .showButton(segment: intro))
        #expect(sm.evaluate(positionMs: 1_205_000, result: segments, introMode: .ask, outroMode: .detect, now: 12) == .showButton(segment: outro))
    }

    @Test("Countdown mode runs 3-second countdown then skips and suppresses re-entry")
    func countdownTriggersSkipAfterThreeSeconds() {
        var sm = PlayerSegmentSkipStateMachine(countdownDurationSeconds: 3)
        #expect(sm.evaluate(positionMs: 10_000, result: segments, introMode: .countdown, outroMode: .never, now: 50.0) == .countdown(segment: intro, remainingSeconds: 3))
        #expect(sm.evaluate(positionMs: 11_000, result: segments, introMode: .countdown, outroMode: .never, now: 51.0) == .countdown(segment: intro, remainingSeconds: 2))
        #expect(sm.evaluate(positionMs: 12_000, result: segments, introMode: .countdown, outroMode: .never, now: 52.0) == .countdown(segment: intro, remainingSeconds: 1))
        #expect(sm.evaluate(positionMs: 13_000, result: segments, introMode: .countdown, outroMode: .never, now: 53.0) == .skipNow(segment: intro))
        #expect(sm.isSuppressed(intro))

        // Scrubbing back inside intro now shows only the manual button.
        #expect(sm.evaluate(positionMs: 25_000, result: segments, introMode: .countdown, outroMode: .never, now: 60.0) == .showButton(segment: intro))
    }

    @Test("Cancelling countdown suppresses auto-skip and keeps manual button visible")
    func cancelCountdownSuppresses() {
        var sm = PlayerSegmentSkipStateMachine(countdownDurationSeconds: 3)
        #expect(sm.evaluate(positionMs: 10_000, result: segments, introMode: .countdown, outroMode: .never, now: 1.0) == .countdown(segment: intro, remainingSeconds: 3))
        sm.cancelCountdown(for: intro)
        #expect(sm.isSuppressed(intro))
        #expect(sm.evaluate(positionMs: 14_000, result: segments, introMode: .countdown, outroMode: .never, now: 10.0) == .showButton(segment: intro))
    }

    @Test("Auto mode skips once and suppresses when user scrubs back into intro or outro")
    func autoModeSuppressesOnSeekBackForBothIntroAndOutro() {
        var sm = PlayerSegmentSkipStateMachine()
        #expect(sm.evaluate(positionMs: 20_000, result: segments, introMode: .auto, outroMode: .auto, now: 1.0) == .skipNow(segment: intro))
        #expect(sm.evaluate(positionMs: 95_000, result: segments, introMode: .auto, outroMode: .auto, now: 2.0) == .none)
        // Scrub back into intro
        #expect(sm.evaluate(positionMs: 30_000, result: segments, introMode: .auto, outroMode: .auto, now: 3.0) == .showButton(segment: intro))

        // Outro: user seeks from past end back inside credits without prior skip
        var sm2 = PlayerSegmentSkipStateMachine()
        #expect(sm2.evaluate(positionMs: 1_295_000, result: segments, introMode: .auto, outroMode: .auto, now: 1.0) == .none)
        #expect(sm2.evaluate(positionMs: 1_250_000, result: segments, introMode: .auto, outroMode: .auto, now: 2.0) == .showButton(segment: outro))
        #expect(sm2.isSuppressed(outro))
    }

    @Test("Reset clears suppression when switching episodes")
    func resetClearsSuppression() {
        var sm = PlayerSegmentSkipStateMachine()
        sm.markSkipped(intro)
        #expect(sm.isSuppressed(intro))
        sm.reset()
        #expect(!sm.isSuppressed(intro))
        #expect(sm.evaluate(positionMs: 15_000, result: segments, introMode: .auto, outroMode: .never, now: 1.0) == .skipNow(segment: intro))
    }

    @Test("Leaving segment before countdown finishes resets countdown timer on re-entry")
    func leavingBeforeExpiryResetsCountdown() {
        var sm = PlayerSegmentSkipStateMachine(countdownDurationSeconds: 3)
        #expect(sm.evaluate(positionMs: 10_500, result: segments, introMode: .countdown, outroMode: .never, now: 10.0) == .countdown(segment: intro, remainingSeconds: 3))
        #expect(sm.evaluate(positionMs: 2_000, result: segments, introMode: .countdown, outroMode: .never, now: 12.0) == .none)
        #expect(sm.evaluate(positionMs: 10_500, result: segments, introMode: .countdown, outroMode: .never, now: 20.0) == .countdown(segment: intro, remainingSeconds: 3))
    }
}

// MARK: - 2. PlayerKeyboardMonitor Tests

@Suite("Player Keyboard Shortcuts Tests")
struct PlayerKeyboardMonitorTests {
    @Test("Resolves all basic playback shortcuts")
    func basicShortcuts() {
        #expect(PlayerKeyAction.resolve(keyCode: PlayerKeyAction.keyCodeSpace, charactersIgnoringModifiers: " ", modifiers: []) == .playPause)
        #expect(PlayerKeyAction.resolve(keyCode: PlayerKeyAction.keyCodeLeftArrow, charactersIgnoringModifiers: nil, modifiers: []) == .seek(seconds: -5))
        #expect(PlayerKeyAction.resolve(keyCode: PlayerKeyAction.keyCodeRightArrow, charactersIgnoringModifiers: nil, modifiers: []) == .seek(seconds: 5))
        #expect(PlayerKeyAction.resolve(keyCode: PlayerKeyAction.keyCodeUpArrow, charactersIgnoringModifiers: nil, modifiers: []) == .volume(delta: 5))
        #expect(PlayerKeyAction.resolve(keyCode: PlayerKeyAction.keyCodeDownArrow, charactersIgnoringModifiers: nil, modifiers: []) == .volume(delta: -5))
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "m", modifiers: []) == .toggleMute)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "f", modifiers: []) == .toggleFullscreen)
        #expect(PlayerKeyAction.resolve(keyCode: PlayerKeyAction.keyCodeEscape, charactersIgnoringModifiers: nil, modifiers: []) == .escape)
    }

    @Test("Resolves learning sentence, pin, translation, speed, and video version shortcuts")
    func extendedShortcuts() {
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "a", modifiers: []) == .previousSentence)
        #expect(PlayerKeyAction.resolve(keyCode: PlayerKeyAction.keyCodeLeftArrow, charactersIgnoringModifiers: nil, modifiers: [.shift]) == .previousSentence)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "d", modifiers: []) == .nextSentence)
        #expect(PlayerKeyAction.resolve(keyCode: PlayerKeyAction.keyCodeRightArrow, charactersIgnoringModifiers: nil, modifiers: [.shift]) == .nextSentence)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "r", modifiers: []) == .repeatSentence)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "t", modifiers: []) == .toggleAlwaysOnTop)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "t", modifiers: [.shift]) == .toggleTranslation)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "T", modifiers: [.shift]) == .toggleTranslation)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "[", modifiers: []) == .speedDown)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "]", modifiers: []) == .speedUp)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "\\", modifiers: []) == .speedReset)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "v", modifiers: [.shift]) == .videoVersions)
    }

    @Test("Rejects command, control, option combinations and unrelated keys")
    func modifierAndUnmappedGuards() {
        #expect(PlayerKeyAction.resolve(keyCode: PlayerKeyAction.keyCodeSpace, charactersIgnoringModifiers: " ", modifiers: [.command]) == nil)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "f", modifiers: [.command, .control]) == nil)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "m", modifiers: [.option]) == nil)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "v", modifiers: []) == nil)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "q", modifiers: []) == nil)
        #expect(PlayerKeyAction.resolve(keyCode: PlayerKeyAction.keyCodeSpace, charactersIgnoringModifiers: " ", modifiers: [.shift]) == nil)
        #expect(PlayerKeyAction.resolve(keyCode: 0, charactersIgnoringModifiers: "m", modifiers: [.shift]) == nil)
    }

    @Test("Escape works even with Shift modifier")
    func escapeWithShiftStillResolves() {
        #expect(PlayerKeyAction.resolve(keyCode: PlayerKeyAction.keyCodeEscape, charactersIgnoringModifiers: nil, modifiers: [.shift]) == .escape)
    }
}

// MARK: - 3. DanmakuOverlayController Tests

@Suite("Danmaku Overlay Controller Tests")
@MainActor
struct DanmakuOverlayControllerTests {
    @Test("Incremental entry, non-overlapping scroll lanes, and lifetime expiry")
    func incrementalEntryAndExpiry() {
        let settings = DanmakuSettings(speed: 1.0) // scroll lifetime = 8000ms
        let comments = [
            DanmakuComment(timeMs: 1_000, mode: 1, color: 0xFFFFFF, text: "First"),
            DanmakuComment(timeMs: 1_200, mode: 1, color: 0xFFFFFF, text: "Second"),
            DanmakuComment(timeMs: 2_000, mode: 5, color: 0xFF0000, text: "TopFixed"),
        ]
        let session = DanmakuSession(settings: settings, comments: comments)
        let controller = DanmakuOverlayController(session: session)

        controller.advance(to: 1_500)
        #expect(controller.live.count == 2)
        #expect(controller.live[0].lane != controller.live[1].lane)

        controller.advance(to: 2_500)
        #expect(controller.live.count == 3)

        // Past fixed lifetime (5000ms after 2000ms -> 7000ms), TopFixed expires, scrolls remain until ~9000ms
        controller.advance(to: 4_900)
        #expect(controller.live.count == 3)
        controller.advance(to: 7_200)
        #expect(controller.live.contains(where: { $0.comment.text == "TopFixed" }) == false)
        #expect(controller.live.count == 2)

        // Past scroll lifetime (8000ms after 1200ms -> 9200ms)
        controller.advance(to: 9_500)
        #expect(controller.live.isEmpty)
    }

    @Test("Large seek clears stale comments and rebuilds current window")
    func seekRebuildsActiveWindow() {
        let settings = DanmakuSettings(speed: 1.0)
        let comments = [
            DanmakuComment(timeMs: 1_000, mode: 1, color: 0xFFFFFF, text: "Early"),
            DanmakuComment(timeMs: 30_000, mode: 1, color: 0xFFFFFF, text: "MidA"),
            DanmakuComment(timeMs: 32_000, mode: 4, color: 0x00FF00, text: "MidBottom"),
            DanmakuComment(timeMs: 90_000, mode: 1, color: 0xFFFFFF, text: "Late"),
        ]
        let controller = DanmakuOverlayController(session: DanmakuSession(settings: settings, comments: comments))
        controller.advance(to: 1_500)
        #expect(controller.live.map(\.comment.text) == ["Early"])

        // Forward seek > 2.5s
        controller.advance(to: 33_000)
        #expect(controller.live.map(\.comment.text).contains("Early") == false)
        #expect(controller.live.map(\.comment.text).contains("MidA"))
        #expect(controller.live.map(\.comment.text).contains("MidBottom"))
        #expect(controller.live.map(\.comment.text).contains("Late") == false)

        // Backward seek rebuilds early window
        controller.advance(to: 1_500)
        #expect(controller.live.map(\.comment.text) == ["Early"])
    }

    @Test("Live count stays capped under dense bursts")
    func liveCapEnforced() {
        let settings = DanmakuSettings(speed: 1.0)
        let burst = (0..<120).map { i in
            DanmakuComment(timeMs: 1_000 + i * 5, mode: 1, color: 0xFFFFFF, text: "Burst \(i)")
        }
        let controller = DanmakuOverlayController(session: DanmakuSession(settings: settings, comments: burst))
        controller.advance(to: 2_000)
        #expect(controller.live.count <= DanmakuOverlayController.maxLiveCount)
    }

    @Test("Replacing session clears old items and rebuilds immediately")
    func replaceSessionRebuilds() {
        let controller = DanmakuOverlayController(
            session: DanmakuSession(settings: DanmakuSettings(), comments: [
                DanmakuComment(timeMs: 1_000, mode: 1, color: 0xFFFFFF, text: "Old")
            ])
        )
        controller.advance(to: 1_500)
        #expect(controller.live.map(\.comment.text) == ["Old"])

        let next = DanmakuSession(settings: DanmakuSettings(), comments: [
            DanmakuComment(timeMs: 1_200, mode: 1, color: 0xFFFFFF, text: "New")
        ])
        controller.replaceSession(next, currentPositionMs: 1_500)
        #expect(controller.live.map(\.comment.text) == ["New"])
    }
}

// MARK: - 4. PlayerViewModel & Timeline Logic Tests

@Suite("PlayerViewModel Logic & Lifecycle Tests")
@MainActor
struct PlayerViewModelLogicTests {
    @Test("PlayerTimelineState formats timestamps and isolates scrubbing")
    func timelineStateFormattingAndScrubbing() {
        let timeline = PlayerTimelineState(positionSec: 65, durationSec: 3723, bufferedSec: 120)
        #expect(timeline.positionMs == 65_000)
        #expect(timeline.displayPositionSec == 65)
        #expect(PlayerTimelineState.formatTime(0) == "0:00")
        #expect(PlayerTimelineState.formatTime(65) == "1:05")
        #expect(PlayerTimelineState.formatTime(3723) == "1:02:03")

        timeline.scrubbingPositionSec = 1800
        #expect(timeline.displayPositionSec == 1800)
        #expect(abs(timeline.progress - (1800.0 / 3723.0)) < 0.0001)
        timeline.reset()
        #expect(timeline.positionSec == 0)
        #expect(timeline.durationSec == 0)
        #expect(timeline.scrubbingPositionSec == nil)
    }

    @Test("Word hover debounce auto-pauses playing media and resumes on exit")
    func wordHoverAutoPauseAndResume() async throws {
        let (state, dir, _) = try makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }
        seedDictionaryEntry(in: state, word: "hello", meaning: "你好")
        state.settings.wordHoverLookup = true

        var playCalls = 0
        var pauseCalls = 0
        let vm = PlayerViewModel(
            appState: state,
            autoCreateEngine: false,
            hoverDebounceNs: 20_000_000,
            hoverDismissNs: 20_000_000,
            playCallbackOverride: { playCalls += 1 },
            pauseCallbackOverride: { pauseCalls += 1 }
        )
        vm.isPaused = false
        vm.isPlaying = true

        vm.onWordHoverBegan(rawWord: "\"Hello,\"", contextSentence: "Hello, world!")
        // Before debounce fires, should not have paused yet.
        #expect(pauseCalls == 0)

        let lookedUp = await waitUntil { vm.hoverWord?.entry != nil }
        #expect(lookedUp)
        #expect(pauseCalls == 1)
        #expect(vm.pausedByWordHover == true)
        #expect(vm.hoverWord?.normalizedWord == "Hello")
        #expect(vm.hoverWord?.entry?.definitions.first?.meanings.first == "你好")

        // Hovering into the card prevents dismissal when leaving the word.
        vm.onWordHoverEnded()
        vm.onHoverCardEntered()
        try await Task.sleep(nanoseconds: 60_000_000)
        #expect(vm.hoverWord != nil)
        #expect(playCalls == 0)

        // Leaving the card dismisses and resumes because pausedByWordHover == true.
        vm.onHoverCardExited()
        let dismissed = await waitUntil { vm.hoverWord == nil }
        #expect(dismissed)
        #expect(vm.pausedByWordHover == false)
        #expect(playCalls == 1)

        await vm.teardown()
    }

    @Test("Word hover does NOT auto-resume if user was already paused")
    func wordHoverDoesNotResumeUserPause() async throws {
        let (state, dir, _) = try makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }
        seedDictionaryEntry(in: state, word: "focus", meaning: "专注")
        state.settings.wordHoverLookup = true

        var playCalls = 0
        var pauseCalls = 0
        let vm = PlayerViewModel(
            appState: state,
            autoCreateEngine: false,
            hoverDebounceNs: 10_000_000,
            hoverDismissNs: 10_000_000,
            playCallbackOverride: { playCalls += 1 },
            pauseCallbackOverride: { pauseCalls += 1 }
        )
        vm.isPaused = true
        vm.isPlaying = false

        vm.onWordHoverBegan(rawWord: "focus", contextSentence: "Keep your focus.")
        let lookedUp = await waitUntil { vm.hoverWord?.entry != nil }
        #expect(lookedUp)
        #expect(pauseCalls == 0)
        #expect(vm.pausedByWordHover == false)
        #expect(vm.hoverWord?.normalizedWord == "focus")

        vm.onWordHoverEnded()
        let dismissed = await waitUntil { vm.hoverWord == nil }
        #expect(dismissed)
        #expect(playCalls == 0)

        await vm.teardown()
    }

    @Test("EOF resolution covers sequential, singleOnce, singleLoop, listLoop, and shuffle")
    func eofResolutionAllModes() {
        #expect(PlayerViewModel.resolveNextIndexOnEOF(length: 3, currentIndex: 0, mode: .sequential, shuffleEnabled: false) == 1)
        #expect(PlayerViewModel.resolveNextIndexOnEOF(length: 3, currentIndex: 2, mode: .sequential, shuffleEnabled: false) == nil)
        #expect(PlayerViewModel.resolveNextIndexOnEOF(length: 3, currentIndex: 1, mode: .singleOnce, shuffleEnabled: false) == nil)
        #expect(PlayerViewModel.resolveNextIndexOnEOF(length: 3, currentIndex: 1, mode: .singleLoop, shuffleEnabled: false) == 1)
        #expect(PlayerViewModel.resolveNextIndexOnEOF(length: 3, currentIndex: 2, mode: .listLoop, shuffleEnabled: false) == 0)

        // Shuffle never picks same track when length > 1
        #expect(PlayerViewModel.resolveNextIndexOnEOF(length: 4, currentIndex: 2, mode: .listLoop, shuffleEnabled: true, randomIndex: { _ in 2 }) == 3)
        #expect(PlayerViewModel.resolveNextIndexOnEOF(length: 4, currentIndex: 2, mode: .sequential, shuffleEnabled: true, randomIndex: { _ in 0 }) == 0)
        #expect(PlayerViewModel.resolveNextIndexOnEOF(length: 1, currentIndex: 0, mode: .listLoop, shuffleEnabled: true, randomIndex: { _ in 0 }) == 0)
    }

    @Test("SubtitleWordTokenizer preserves punctuation and matches WordToken occurrences")
    func subtitleTokenizationAndHighlighting() {
        let line = "Don't stop — believe!"
        let pieces = SubtitleWordTokenizer.tokenize(line)
        let interactive = pieces.compactMap(\.normalizedWord)
        #expect(interactive == ["Don't", "stop", "believe"])

        let hits = WordToken.findOccurrences(in: line, word: "believe")
        #expect(hits.count == 1)
        #expect(hits[0].substring(in: line) == "believe")
    }

    @Test("Teardown clears activePlaybackFlusher, detaches layer, reports final position, and is idempotent")
    func teardownIdempotencyAndOrdering() async throws {
        let (state, dir, _) = try makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        var events: [String] = []
        let vm = PlayerViewModel(appState: state, autoCreateEngine: false)
        vm.installPlaybackFlusher()
        #expect(state.playbackQueue.activePlaybackFlusher != nil)

        vm.timeline.positionSec = 142.5
        vm.detachVideoLayer = {
            events.append("detachLayer")
        }
        vm.onTeardownFlush = { pos in
            events.append("flush:\(pos)")
        }

        await vm.teardown()
        await vm.teardown() // second call must be a complete no-op

        #expect(state.playbackQueue.activePlaybackFlusher == nil)
        #expect(events == ["flush:142.5", "detachLayer"])
    }

    @Test("Drawers are mutually exclusive and Escape dismisses overlays in priority order")
    func drawerExclusivityAndEscapeOrder() async throws {
        let (state, dir, host) = try makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vm = PlayerViewModel(appState: state, autoCreateEngine: false)
        vm.isFullscreen = true

        vm.toggleDrawer(.playlist)
        #expect(vm.activeDrawer == .playlist)
        vm.toggleDrawer(.subtitles)
        #expect(vm.activeDrawer == .subtitles)

        vm.activePopover = .tracks
        vm.hoverWord = HoverWordState(rawWord: "test", normalizedWord: "test", contextSentence: "a test", isLoading: false)
        vm.dictionarySheetPresented = true

        #expect(vm.handleKeyAction(.escape) == true)
        #expect(vm.dictionarySheetPresented == false)

        #expect(vm.handleKeyAction(.escape) == true)
        #expect(vm.hoverWord == nil)

        #expect(vm.handleKeyAction(.escape) == true)
        #expect(vm.activePopover == nil)

        #expect(vm.handleKeyAction(.escape) == true)
        #expect(vm.activeDrawer == nil)

        #expect(vm.handleKeyAction(.escape) == true)
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(host.calls.contains("setPlayerFullscreen:false"))

        await vm.teardown()
    }

    @Test("Speed step presets, reset, mute restore, and blind-listening translation toggle")
    func speedMuteAndTranslationActions() async throws {
        let (state, dir, _) = try makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vm = PlayerViewModel(appState: state, autoCreateEngine: false)
        vm.setSpeed(1.0)
        #expect(vm.handleKeyAction(.speedUp) == true)
        #expect(vm.speed == 1.25)
        #expect(vm.handleKeyAction(.speedDown) == true)
        #expect(vm.speed == 1.0)
        vm.setSpeed(2.0)
        #expect(vm.handleKeyAction(.speedReset) == true)
        #expect(vm.speed == 1.0)

        vm.setBaseVolume(65)
        #expect(vm.handleKeyAction(.toggleMute) == true)
        #expect(vm.isMuted == true)
        #expect(vm.effectiveVolume == 0)
        #expect(vm.handleKeyAction(.toggleMute) == true)
        #expect(vm.isMuted == false)
        #expect(vm.baseVolume == 65)

        let beforeTranslation = state.settings.showSubtitleTranslation
        #expect(vm.handleKeyAction(.toggleTranslation) == true)
        #expect(state.settings.showSubtitleTranslation == !beforeTranslation)

        #expect(vm.handleKeyAction(.videoVersions) == true)
        #expect(vm.showDetailsPanel == true)

        await vm.teardown()
    }

    @Test("Sentence navigation returns false outside learning mode and jumps between cues inside it")
    func sentenceNavigationRespectsLearningMode() async throws {
        let (state, dir, _) = try makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vm = PlayerViewModel(appState: state, autoCreateEngine: false)
        vm.timeline.durationSec = 30
        vm.cues = [
            SubtitleCue(start: 2, end: 5, text: "First line"),
            SubtitleCue(start: 8, end: 11, text: "Second line"),
            SubtitleCue(start: 15, end: 18, text: "Third line"),
        ]

        state.settings.learningMode = false
        vm.timeline.positionSec = 9
        #expect(vm.handleKeyAction(.nextSentence) == false)

        state.settings.learningMode = true
        #expect(vm.handleKeyAction(.nextSentence) == true)
        #expect(vm.timeline.positionSec == 15)
        #expect(vm.handleKeyAction(.previousSentence) == true)
        #expect(vm.timeline.positionSec == 8)

        vm.toggleRepeatCurrentSentence()
        #expect(vm.loopingCueIndex == 1)
        vm.toggleRepeatCurrentSentence()
        #expect(vm.loopingCueIndex == nil)

        await vm.teardown()
    }

    @Test("Danmaku offset clamps and rebuilds shifted session immediately")
    func danmakuOffsetRebuildsSession() async throws {
        let (state, dir, _) = try makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vm = PlayerViewModel(appState: state, autoCreateEngine: false)
        vm.danmakuComments = [
            DanmakuComment(timeMs: 2_000, mode: 1, color: 0xFFFFFF, text: "Hello DM")
        ]
        vm.setDanmakuOffset(3_000)
        #expect(vm.danmakuOffsetMs == 3_000)
        #expect(vm.danmakuController.session.comments.first?.timeMs == 5_000)

        vm.setDanmakuOffset(999_999)
        #expect(vm.danmakuOffsetMs == 300_000)
        vm.setDanmakuOffset(-999_999)
        #expect(vm.danmakuOffsetMs == -300_000)

        await vm.teardown()
    }

    @Test("Subtitle delay clamps to [-60, +60] rounded to 0.1s")
    func subtitleDelayClamping() async throws {
        let (state, dir, _) = try makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vm = PlayerViewModel(appState: state, autoCreateEngine: false)
        vm.setSubtitleDelay(1.24)
        #expect(vm.subtitleDelaySec == 1.2)
        vm.setSubtitleDelay(99)
        #expect(vm.subtitleDelaySec == 60.0)
        vm.setSubtitleDelay(-99)
        #expect(vm.subtitleDelaySec == -60.0)

        await vm.teardown()
    }

    @Test("chapterTitle(at:in:) handles empty, before first, inside, empty title, and after last")
    func chapterTitleBoundaryMatching() {
        #expect(PlayerViewModel.chapterTitle(at: 10, in: []) == nil)

        let chapters = [
            MpvChapter(start: 30, title: "Intro"),
            MpvChapter(start: 120, title: "Act I"),
            MpvChapter(start: 300, title: "   "),
            MpvChapter(start: 420, title: "Finale"),
        ]
        #expect(PlayerViewModel.chapterTitle(at: 0, in: chapters) == nil)
        #expect(PlayerViewModel.chapterTitle(at: 29.9, in: chapters) == nil)
        #expect(PlayerViewModel.chapterTitle(at: 30, in: chapters) == "Intro")
        #expect(PlayerViewModel.chapterTitle(at: 119.9, in: chapters) == "Intro")
        #expect(PlayerViewModel.chapterTitle(at: 120, in: chapters) == "Act I")
        #expect(PlayerViewModel.chapterTitle(at: 250, in: chapters) == "Act I")
        #expect(PlayerViewModel.chapterTitle(at: 310, in: chapters) == nil)
        #expect(PlayerViewModel.chapterTitle(at: 420, in: chapters) == "Finale")
        #expect(PlayerViewModel.chapterTitle(at: 9999, in: chapters) == "Finale")
    }

    @Test("formatRemainingTime formats normal, over one hour, and clamped -00:00")
    func formatRemainingTimeCases() {
        #expect(PlayerViewModel.formatRemainingTime(positionSec: 18 * 60 + 42, durationSec: 43 * 60) == "-24:18")
        #expect(PlayerViewModel.formatRemainingTime(positionSec: 0, durationSec: 65) == "-01:05")
        #expect(PlayerViewModel.formatRemainingTime(positionSec: 0, durationSec: 3600 + 2 * 60 + 15) == "-1:02:15")
        #expect(PlayerViewModel.formatRemainingTime(positionSec: 90, durationSec: 90) == "-00:00")
        #expect(PlayerViewModel.formatRemainingTime(positionSec: 120, durationSec: 90) == "-00:00")
        #expect(PlayerViewModel.formatRemainingTime(positionSec: 10, durationSec: 0) == "-00:00")
        #expect(PlayerViewModel.formatRemainingTime(positionSec: -5, durationSec: 60) == "-01:00")
    }

    @Test("Public sentence helpers and isLoopingCurrentSentence reflect state")
    func publicSentenceHelpersAndLoopState() async throws {
        let (state, dir, _) = try makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vm = PlayerViewModel(appState: state, autoCreateEngine: false)
        vm.timeline.durationSec = 30
        vm.cues = [
            SubtitleCue(start: 2, end: 5, text: "First"),
            SubtitleCue(start: 8, end: 11, text: "Second"),
            SubtitleCue(start: 15, end: 18, text: "Third"),
        ]
        state.settings.learningMode = true
        vm.timeline.positionSec = 9

        #expect(vm.jumpToNextSentence() == true)
        #expect(vm.timeline.positionSec == 15)
        #expect(vm.jumpToPreviousSentence() == true)
        #expect(vm.timeline.positionSec == 8)

        #expect(vm.isLoopingCurrentSentence == false)
        vm.toggleRepeatCurrentSentence()
        #expect(vm.isLoopingCurrentSentence == true)
        #expect(vm.loopingCueIndex == 1)
        vm.toggleRepeatCurrentSentence()
        #expect(vm.isLoopingCurrentSentence == false)
        #expect(vm.loopingCueIndex == nil)

        let before = state.settings.showSubtitleTranslation
        vm.toggleSubtitleTranslation()
        #expect(state.settings.showSubtitleTranslation == !before)
        vm.toggleSubtitleTranslation()
        #expect(state.settings.showSubtitleTranslation == before)

        await vm.teardown()
    }

    @Test("Edge-only auto-hide reveals hovered edge, holds while hovering, and hides after exit")
    func edgeHoverRevealAndAutoHide() async throws {
        let (state, dir, _) = try makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        state.settings.autoHideControls = true
        let vm = PlayerViewModel(
            appState: state,
            autoCreateEngine: false,
            controlsHideNs: 40_000_000
        )
        vm.isPaused = false
        vm.isPlaying = true
        vm.topBarVisible = false
        vm.bottomBarVisible = false

        // Middle movement while autoHideControls == true does not pop up hidden bars.
        vm.onPointerActivity(inTopZone: false, inBottomZone: false)
        #expect(vm.topBarVisible == false)
        #expect(vm.bottomBarVisible == false)

        // Hovering top edge reveals only top bar and keeps it visible while staying on top edge.
        vm.onPointerActivity(inTopZone: true, inBottomZone: false)
        #expect(vm.topBarVisible == true)
        #expect(vm.bottomBarVisible == false)
        #expect(vm.pointerInTopZone == true)
        try await Task.sleep(nanoseconds: 90_000_000)
        #expect(vm.topBarVisible == true)
        #expect(vm.bottomBarVisible == false)

        // Moving to bottom edge reveals bottom bar, keeps bottom visible, and lets top hide.
        vm.onPointerActivity(inTopZone: false, inBottomZone: true)
        #expect(vm.bottomBarVisible == true)
        #expect(vm.pointerInTopZone == false)
        #expect(vm.pointerInBottomZone == true)
        let topHidden = await waitUntil(timeoutSeconds: 0.5) { vm.topBarVisible == false }
        #expect(topHidden)
        try await Task.sleep(nanoseconds: 90_000_000)
        #expect(vm.bottomBarVisible == true)

        // Leaving the window clears zone flags and resumes auto-hide.
        vm.onPointerExitedWindow()
        #expect(vm.pointerInTopZone == false)
        #expect(vm.pointerInBottomZone == false)
        let bottomHidden = await waitUntil(timeoutSeconds: 0.5) { vm.bottomBarVisible == false }
        #expect(bottomHidden)

        await vm.teardown()
    }

    @Test("Disabling edge-only mode reveals both bars on middle-zone motion and auto-hides after idle")
    func middleZoneRevealsWhenEdgeOnlyDisabled() async throws {
        let (state, dir, _) = try makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        state.settings.autoHideControls = false
        let vm = PlayerViewModel(
            appState: state,
            autoCreateEngine: false,
            controlsHideNs: 40_000_000
        )
        vm.isPaused = false
        vm.isPlaying = true
        vm.topBarVisible = false
        vm.bottomBarVisible = false

        vm.onPointerActivity(inTopZone: false, inBottomZone: false)
        #expect(vm.topBarVisible == true)
        #expect(vm.bottomBarVisible == true)

        let bothHidden = await waitUntil(timeoutSeconds: 0.5) {
            vm.topBarVisible == false && vm.bottomBarVisible == false
        }
        #expect(bothHidden)

        await vm.teardown()
    }

    @Test("Drawers popover coordinates with playlist, chapters, and subtitles drawers")
    func drawersPopoverDismissesWhenSelectingDrawer() async throws {
        let (state, dir, _) = try makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vm = PlayerViewModel(appState: state, autoCreateEngine: false)

        for kind in [PlayerDrawerKind.playlist, .chapters, .subtitles] {
            vm.togglePopover(.drawers)
            #expect(vm.activePopover == .drawers)

            vm.toggleDrawer(kind)
            #expect(vm.activeDrawer == kind)
            #expect(vm.activePopover == nil)
        }

        // Opening the picker while a drawer is active and clicking the same drawer closes both.
        vm.togglePopover(.drawers)
        #expect(vm.activePopover == .drawers)
        #expect(vm.activeDrawer == .subtitles)
        vm.toggleDrawer(.subtitles)
        #expect(vm.activeDrawer == nil)
        #expect(vm.activePopover == nil)

        await vm.teardown()
    }

    @Test("PlayerPointerEdgeDetector handles flipped NSHostingView and unflipped NSView coordinates")
    func pointerEdgeDetectorFlippedAndUnflipped() {
        let bounds = CGRect(x: 0, y: 0, width: 1280, height: 720)

        // Flipped (NSHostingView): y = 0 at top, y = 720 at bottom
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 640, y: 0), in: bounds, isFlipped: true)
            == .init(inTopZone: true, inBottomZone: false))
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 640, y: 86), in: bounds, isFlipped: true)
            == .init(inTopZone: true, inBottomZone: false))
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 640, y: 87), in: bounds, isFlipped: true)
            == .init(inTopZone: false, inBottomZone: false))
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 640, y: 360), in: bounds, isFlipped: true)
            == .init(inTopZone: false, inBottomZone: false))
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 640, y: 589), in: bounds, isFlipped: true)
            == .init(inTopZone: false, inBottomZone: false))
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 640, y: 590), in: bounds, isFlipped: true)
            == .init(inTopZone: false, inBottomZone: true))
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 640, y: 719), in: bounds, isFlipped: true)
            == .init(inTopZone: false, inBottomZone: true))

        // Unflipped (standard NSView): y = 0 at bottom, y = 720 at top
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 640, y: 0), in: bounds, isFlipped: false)
            == .init(inTopZone: false, inBottomZone: true))
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 640, y: 130), in: bounds, isFlipped: false)
            == .init(inTopZone: false, inBottomZone: true))
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 640, y: 131), in: bounds, isFlipped: false)
            == .init(inTopZone: false, inBottomZone: false))
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 640, y: 360), in: bounds, isFlipped: false)
            == .init(inTopZone: false, inBottomZone: false))
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 640, y: 633), in: bounds, isFlipped: false)
            == .init(inTopZone: false, inBottomZone: false))
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 640, y: 634), in: bounds, isFlipped: false)
            == .init(inTopZone: true, inBottomZone: false))
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 640, y: 719), in: bounds, isFlipped: false)
            == .init(inTopZone: true, inBottomZone: false))

        // Out of bounds returns nil in both coordinate systems
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: -1, y: 10), in: bounds, isFlipped: true) == nil)
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 100, y: -1), in: bounds, isFlipped: true) == nil)
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 100, y: 721), in: bounds, isFlipped: false) == nil)
        #expect(PlayerPointerEdgeDetector.zones(point: CGPoint(x: 1281, y: 300), in: bounds, isFlipped: false) == nil)
    }
}
