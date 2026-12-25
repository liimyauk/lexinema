import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import LexinemaCore
import XCTest
@testable import LexinemaPlayback

enum PlaybackTestMedia {
    /// Generates a tiny 320x240 H.264 MP4 (~1s at 30fps) using AVAssetWriter.
    static func makeTinyMP4(durationSeconds: Double = 1.0, fps: Int32 = 30) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_playback_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("tiny.mp4")

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let width = 320
        let height = 240
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: attrs
        )
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let totalFrames = max(1, Int((durationSeconds * Double(fps)).rounded()))
        for frame in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.005)
            }
            var buffer: CVPixelBuffer?
            let pool = adaptor.pixelBufferPool!
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
            guard let pb = buffer else { continue }
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                let r = UInt8((frame * 8) % 256)
                let g = UInt8(64)
                let b = UInt8(200 - ((frame * 5) % 200))
                for y in 0..<height {
                    let row = ptr + y * bytesPerRow
                    for x in 0..<width {
                        row[x * 4 + 0] = 255
                        row[x * 4 + 1] = r
                        row[x * 4 + 2] = g
                        row[x * 4 + 3] = b
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            let pts = CMTime(value: CMTimeValue(frame), timescale: fps)
            adaptor.append(pb, withPresentationTime: pts)
        }

        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        if let err = writer.error { throw err }
        return url
    }
}

final class MPVEngineAndConfigTests: XCTestCase {
    // MARK: - MpvConfiguration

    func testContractOptionsMatchFixtureExactly() throws {
        // Resolve Fixtures/contract/mpv_options.txt relative to this test file.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // LexinemaPlaybackTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // LexinemaKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
        let fixtureURL = repoRoot.appendingPathComponent("Fixtures/contract/mpv_options.txt")
        let raw = try String(contentsOf: fixtureURL, encoding: .utf8)
        let expected = raw.split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertEqual(expected.count, 34)
        XCTAssertEqual(MpvConfiguration.contractOptions, expected)
        XCTAssertEqual(Set(MpvConfiguration.specs.map(\.name)), Set(expected))
        XCTAssertEqual(MpvConfiguration.specs.count, 34)
    }

    func testConfigurationDefaultsAndHDRProperties() {
        XCTAssertEqual(MpvConfiguration.defaultBufferBytes, 128 * 1024 * 1024)
        XCTAssertEqual(MpvConfiguration.defaultUserAgent, "Lexinema/1.0.0")

        let cfg = MpvConfiguration(cacheDirectory: "/tmp/cache", volume: 80, speed: 1.5)
        let vals = cfg.optionValues
        XCTAssertNil(vals["audio-bitrate"])
        XCTAssertNil(vals["demuxer-cache-time"])
        XCTAssertNil(vals["sub-text"])
        XCTAssertNil(vals["http-header-fields"])
        XCTAssertEqual(vals["cache-dir"], "/tmp/cache")
        XCTAssertEqual(vals["demuxer-max-bytes"], String(128 * 1024 * 1024))
        XCTAssertEqual(vals["demuxer-max-back-bytes"], String(128 * 1024 * 1024))
        XCTAssertEqual(vals["volume"], "80")
        XCTAssertEqual(vals["speed"], "1.5")

        let runtime = cfg.runtimePropertyDictionary
        XCTAssertEqual(runtime["osc"], "1")
        XCTAssertEqual(runtime["user-agent"], "Lexinema/1.0.0")
        XCTAssertEqual(runtime["cache-secs"], "600")
        XCTAssertEqual(runtime["cache-dir"], "/tmp/cache")

        let hdr = MpvConfiguration.hdrPropertyDictionary
        XCTAssertEqual(hdr.count, 4)
        XCTAssertEqual(hdr["tone-mapping"], "auto")
        XCTAssertEqual(hdr["hdr-compute-peak"], "auto")
        XCTAssertEqual(hdr["target-colorspace-hint"], "yes")
        XCTAssertEqual(hdr["gamut-mapping-mode"], "perceptual")
    }

    // MARK: - MpvLogBridge

    func testLogBridgeLevelMappingAndFormatting() throws {
        XCTAssertEqual(MpvLogBridge.level(for: "fatal"), .warn)
        XCTAssertEqual(MpvLogBridge.level(for: "ERROR"), .warn)
        XCTAssertEqual(MpvLogBridge.level(for: " warn "), .warn)
        XCTAssertEqual(MpvLogBridge.level(for: "info"), .debug)
        XCTAssertEqual(MpvLogBridge.level(for: "v"), .debug)
        XCTAssertEqual(MpvLogBridge.level(for: "debug"), .debug)

        let event = MPVLogEvent(prefix: "lavf", level: "error", text: "Failed to create file cache.\n")
        XCTAssertEqual(MpvLogBridge.formatLine(event), "[lavf] error: Failed to create file cache.\n")

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_log_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let appLog = AppLog.start(supportDirectory: tempDir)
        let bridge = MpvLogBridge(log: appLog)
        bridge.forward(event)
        appLog.flush()
        let files = try FileManager.default.contentsOfDirectory(
            at: tempDir.appendingPathComponent("logs"),
            includingPropertiesForKeys: nil
        )
        let content = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        XCTAssertTrue(content.contains("WARN  [lexinema.playback.mpv] [lavf] error: Failed to create file cache."))
        appLog.dispose()
    }

    // MARK: - MpvChapters

    func testParseMpvChaptersFormats() {
        XCTAssertTrue(parseMpvChapters(nil).isEmpty)
        XCTAssertTrue(parseMpvChapters("").isEmpty)
        XCTAssertTrue(parseMpvChapters("[]").isEmpty)

        let mpvStyle = "[{title=Opening,time=0.000000},{time=120.5,title=\"Part \\\"2\\\"\"},{title=,time=30.25}]"
        let parsed = parseMpvChapters(mpvStyle)
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0], MpvChapter(start: 0.0, title: "Opening"))
        XCTAssertEqual(parsed[1], MpvChapter(start: 30.25, title: ""))
        XCTAssertEqual(parsed[2], MpvChapter(start: 120.5, title: "Part \"2\""))

        let jsonStyle = #"[{"time": 90.0, "title": "Credits"}, {"title": "Cold Open", "time": 0}]"#
        let parsedJson = parseMpvChapters(jsonStyle)
        XCTAssertEqual(parsedJson.map(\.title), ["Cold Open", "Credits"])
        XCTAssertEqual(parsedJson.map(\.startMilliseconds), [0, 90_000])
    }

    // MARK: - MpvCachePolicy

    func testCachePolicyAndTargetEligibility() {
        let always = MpvCachePolicy(mode: .always, learningMode: false)
        XCTAssertTrue(always.shouldCache(isRemote: true))
        XCTAssertFalse(always.shouldCache(isRemote: false))

        let off = MpvCachePolicy(mode: .off, learningMode: true)
        XCTAssertFalse(off.shouldCache(isRemote: true))

        let followOff = MpvCachePolicy(cacheModeWire: "followLearning", learningMode: false)
        XCTAssertFalse(followOff.shouldCache(isRemote: true))

        let followOn = MpvCachePolicy(cacheModeWire: "followLearning", learningMode: true)
        XCTAssertTrue(followOn.shouldCache(isRemote: true))

        XCTAssertFalse(isCacheableTarget(localPath: "/tmp/a.mp4", url: nil))
        XCTAssertFalse(isCacheableTarget(url: "ftp://example.com/a.mp4"))
        XCTAssertFalse(isCacheableTarget(url: "http://127.0.0.1:8080/bridge/abc"))
        XCTAssertFalse(isCacheableTarget(url: "https://cdn.example.com/live/index.m3u8?token=1"))
        XCTAssertTrue(isCacheableTarget(url: "https://cdn.example.com/movie.mkv"))
        XCTAssertEqual(openedThroughCacheLine(false), "Opened media through the playback cache: false")
        XCTAssertEqual(playbackCacheConfigureFailedMessage, "Failed to configure the playback cache")
    }

    // MARK: - Real libmpv Engine Lifecycle

    func testMPVPlayerEngineLifecycleAndControls() throws {
        let cfg = MpvConfiguration(volume: 85, speed: 1.25)
        let engine = try MPVPlayerEngine(configuration: cfg, vo: "null", ao: "null", hwdec: "no", logLevel: "warn")
        defer { engine.shutdown() }

        XCTAssertTrue(engine.isActive)
        XCTAssertEqual(engine.getPropertyString("tone-mapping"), "auto")
        XCTAssertEqual(engine.getPropertyString("hdr-compute-peak"), "auto")
        XCTAssertEqual(engine.getPropertyString("gamut-mapping-mode"), "perceptual")

        XCTAssertTrue(engine.setVolume(150))
        XCTAssertEqual(Double(engine.getPropertyString("volume") ?? "0") ?? 0, 150, accuracy: 0.5)

        XCTAssertTrue(engine.setSpeed(2.0))
        XCTAssertEqual(Double(engine.getPropertyString("speed") ?? "0") ?? 0, 2.0, accuracy: 0.01)

        XCTAssertTrue(engine.setSubtitleDelay(0.5))
        XCTAssertEqual(Double(engine.getPropertyString("sub-delay") ?? "0") ?? 0, 0.5, accuracy: 0.01)

        XCTAssertTrue(engine.setRawASSStyle(enabled: true))
        XCTAssertEqual(engine.getPropertyString("sub-ass"), "yes")
        XCTAssertEqual(engine.getPropertyString("sub-visibility"), "yes")

        XCTAssertTrue(engine.setRawASSStyle(enabled: false))
        XCTAssertEqual(engine.getPropertyString("sub-ass"), "no")
        XCTAssertEqual(engine.getPropertyString("sub-visibility"), "no")

        engine.shutdown()
        engine.shutdown() // idempotent
        XCTAssertFalse(engine.isActive)
    }

    func testMPVPlayerEngineOpensSyntheticMP4AndObservesState() async throws {
        let mp4URL = try PlaybackTestMedia.makeTinyMP4(durationSeconds: 1.0)
        defer { try? FileManager.default.removeItem(at: mp4URL.deletingLastPathComponent()) }

        let engine = try MPVPlayerEngine(vo: "null", ao: "null", hwdec: "no", logLevel: "warn", positionThrottleInterval: 0.02)
        defer { engine.shutdown() }

        let loadedExpectation = expectation(description: "duration & videoParams observed")
        let fulfilled = LockFlag()
        engine.onSnapshot = { snap in
            if snap.duration > 0.5 && snap.videoParams.width == 320 && snap.videoParams.height == 240 {
                if fulfilled.setIfUnset() {
                    loadedExpectation.fulfill()
                }
            }
        }

        XCTAssertTrue(engine.open(url: mp4URL.path, autoPlay: true))
        await fulfillment(of: [loadedExpectation], timeout: 5.0)

        XCTAssertTrue(engine.pause())
        XCTAssertTrue(engine.seek(to: 0.4, exact: true))
        XCTAssertTrue(engine.stop())
        engine.shutdown()
    }

    func testMPVPlayerEngineConcurrentPropertyCallsDuringShutdown() throws {
        let engine = try MPVPlayerEngine(vo: "null", ao: "null", hwdec: "no", logLevel: "warn")
        let group = DispatchGroup()
        let workers = DispatchQueue(label: "lexinema.test.mpv.stress", attributes: .concurrent)

        for i in 0..<6 {
            group.enter()
            workers.async {
                defer { group.leave() }
                for j in 0..<250 {
                    _ = engine.setProperty("volume", String(50 + ((i + j) % 50)))
                    _ = engine.getPropertyString("volume")
                    _ = engine.setProperty("speed", "1.25")
                    _ = engine.getPropertyString("speed")
                }
            }
        }

        // Trigger concurrent shutdowns from multiple threads while property calls are in flight.
        Thread.sleep(forTimeInterval: 0.005)
        for _ in 0..<4 {
            group.enter()
            workers.async {
                defer { group.leave() }
                engine.shutdown()
            }
        }

        XCTAssertEqual(group.wait(timeout: .now() + 10.0), .success)
        XCTAssertFalse(engine.isActive)
        XCTAssertFalse(engine.setProperty("volume", "80"))
        XCTAssertNil(engine.getPropertyString("volume"))
    }

    func testMPVVideoLayerDefaultsAndAttachDetach() throws {
        let layer = MPVVideoLayer()
        XCTAssertFalse(layer.isAsynchronous)
        XCTAssertTrue(layer.wantsExtendedDynamicRangeContent)

        let engine = try MPVPlayerEngine(vo: "null", ao: "null", hwdec: "no")
        defer { engine.shutdown() }
        layer.attach(engine: engine)
        layer.detach()
        XCTAssertFalse(engine.hasRenderContext)
    }
}

private final class LockFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var set = false
    func setIfUnset() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if set { return false }
        set = true
        return true
    }
}
