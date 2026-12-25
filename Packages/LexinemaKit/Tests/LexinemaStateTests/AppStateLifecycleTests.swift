import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaLearning
import LexinemaSources
import LexinemaState
import Testing

@Suite("AppState Lifecycle Tests", .serialized)
@MainActor
struct AppStateLifecycleTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-state-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeApp(
        dir: URL,
        prefs: MemoryPrefsBackend = MemoryPrefsBackend(),
        keychain: MemoryKeychainBackend = MemoryKeychainBackend(),
        host: RecordingWindowHost = RecordingWindowHost()
    ) throws -> AppState {
        try AppState(
            supportDirectoryOverride: dir,
            prefsBackend: prefs,
            keychainBackend: keychain,
            windowHost: host,
            systemProxyReader: { ProxySettings(enabled: false) },
            updateBundlePath: "/Applications/Lexinema.app/Contents/MacOS/Lexinema"
        )
    }

    @Test("bootstrap initializes database v9, image cache, device identity, telemetry, and updates")
    func bootstrapInitializesCoreState() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let prefs = MemoryPrefsBackend()
        let host = RecordingWindowHost()
        let app = try makeApp(dir: dir, prefs: prefs, host: host)

        #expect(!app.isBootstrapped)
        await app.bootstrap()
        #expect(app.isBootstrapped)

        let dbPath = dir.appendingPathComponent("lexinema.sqlite")
        let imgDbPath = dir.appendingPathComponent("lexinemaImageCache.db")
        #expect(FileManager.default.fileExists(atPath: dbPath.path))
        #expect(FileManager.default.fileExists(atPath: imgDbPath.path))

        let schemaVersion = app.database.query("PRAGMA user_version").first?.int("user_version")
        #expect(schemaVersion == 9)

        #expect(app.settingsStore.deviceIdentity?.count == DeviceIdentityStore.length)
        #expect(app.settingsStore.telemetryInstallId != nil)
        #expect(app.settingsStore.telemetryLastPingDay != nil)

        // Idempotent second call
        await app.bootstrap()
        #expect(app.isBootstrapped)

        await app.prepareQuit()
    }

    @Test("bootstrap writes Session started contract log containing osVersion=")
    func bootstrapWritesContractLog() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let app = try makeApp(dir: dir)
        await app.bootstrap()
        app.log.flush()

        let logFiles = app.log.sink.listLogs()
        #expect(!logFiles.isEmpty)
        let content = try String(contentsOf: logFiles[0], encoding: .utf8)
        #expect(content.contains("Session started os=macos osVersion="))
        #expect(content.contains("Applied proxy settings enabled=false"))

        await app.prepareQuit()
        let afterQuit = try String(contentsOf: logFiles[0], encoding: .utf8)
        #expect(afterQuit.contains("Session ended trigger=window-close"))
    }

    @Test("cold-launch openFiles buffer before bootstrap and drain immediately after")
    func coldLaunchOpenFilesDrainAfterBootstrap() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let host = RecordingWindowHost()
        let app = try makeApp(dir: dir, host: host)

        app.handleOpenFiles(["/tmp/movie-a.mkv", "  /tmp/movie-b.mp4  ", ""])
        #expect(app.pendingOpenFiles == ["/tmp/movie-a.mkv", "/tmp/movie-b.mp4"])
        #expect(app.playbackQueue.queue.isEmpty)

        await app.bootstrap()
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(app.pendingOpenFiles.isEmpty)
        #expect(app.playbackQueue.queue.count == 2)
        #expect(app.playbackQueue.currentItem?.target.localPath == "/tmp/movie-a.mkv")
        #expect(app.playbackQueue.playToken == 1)
        #expect(host.calls.contains("openPlayer"))

        await app.prepareQuit()
    }

    @Test("prepareQuit invokes activePlaybackFlusher and stops cleanly")
    func prepareQuitInvokesFlusher() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let prefs = MemoryPrefsBackend()
        let app = try makeApp(dir: dir, prefs: prefs)
        await app.bootstrap()

        let flushed = LockBox<Bool>(false)
        app.playbackQueue.activePlaybackFlusher = { @MainActor in
            flushed.set(true)
        }
        app.settings.volume = 42

        await app.prepareQuit()
        #expect(flushed.get())
        #expect(prefs.syncCount >= 1)
    }

    @Test("prepareQuit enforces strict 800ms timeout cap even when flusher hangs")
    func prepareQuitCapsHangingFlusher() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let app = try makeApp(dir: dir)
        await app.bootstrap()

        app.playbackQueue.activePlaybackFlusher = { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }

        let start = Date()
        await app.prepareQuit()
        let elapsed = Date().timeIntervalSince(start)

        #expect(elapsed >= 0.75)
        #expect(elapsed < 1.8)
    }

    @Test("storageUsageSummary and clear cache actions update reported usage")
    func storageSummaryAndClearCaches() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let app = try makeApp(dir: dir)
        await app.bootstrap()

        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: 0x01, count: 120))
        _ = try app.imageCache.put(pngBytes, key: "poster-1", url: "https://example.com/poster.png")
        app.learningCache.putTranslation(cacheKey: "en:zh-CN:hello", translation: "你好", nowMs: 1_000)
        app.learningCache.putDictionaryEntry(
            cacheKey: "ephemeral",
            entryJson: DictionaryEntry(word: "ephemeral", definitions: [DictionaryDefinition(pos: "adj.", meanings: ["短暂的"])]).encode(),
            fetchedAtMs: 1_000
        )

        let before = await app.storageUsageSummary()
        #expect(before.imageCacheBytes == pngBytes.count)
        #expect(before.translationCacheBytes > 0)
        #expect(before.dictionaryCount >= 1)
        #expect(before.totalBytes >= before.imageCacheBytes + before.translationCacheBytes)

        try app.clearImageCache()
        await app.clearLearningCache()
        await app.clearPlaybackCache()

        let after = await app.storageUsageSummary()
        #expect(after.imageCacheBytes == 0)
        #expect(after.translationCacheBytes == 0)
        #expect(after.playbackCacheBytes == 0)

        await app.prepareQuit()
    }

    @Test("emitUiEvent dispatches openSettings and checkUpdates to WindowHost")
    func emitUiEventRoutesToWindowHost() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let host = RecordingWindowHost()
        let app = try makeApp(dir: dir, host: host)
        await app.bootstrap()

        app.emitUiEvent(.openSettings)
        app.emitUiEvent(.checkUpdates)
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(host.calls.contains("openSettings"))
        #expect(host.calls.contains("openUpdateWindow"))
        #expect(app.lastUiEvent == .checkUpdates)

        await app.prepareQuit()
    }

}

private final class LockBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) { self.value = value }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: T) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }
}
