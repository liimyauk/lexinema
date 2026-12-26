import Foundation
import LexinemaCore
import XCTest
@testable import LexinemaPlayback

/// Regression coverage for the "no sound" defect: `MPVPlayerEngine` used to write
/// `ao = "auto"`, which is not an audio driver name in libmpv (`Audio output auto not found!`).
final class MPVAudioOutputRegressionTests: XCTestCase {
    /// The default initializer must leave `--ao` unset so libmpv probes the system driver.
    func testDefaultInitLeavesAudioOutputForLibmpvAutoProbe() throws {
        let engine = try MPVPlayerEngine(vo: "null", hwdec: "no", logLevel: "warn")
        defer { engine.shutdown() }

        XCTAssertTrue(engine.isActive)
        let ao = engine.getPropertyString("ao") ?? ""
        XCTAssertTrue(
            ao.isEmpty,
            "ao must stay unset so libmpv probes the system driver, got: \(ao)"
        )
    }

    /// Guards against regressions from callers that still pass the legacy `"auto"` default.
    func testExplicitAutoAudioDriverIsIgnored() throws {
        let engine = try MPVPlayerEngine(vo: "null", ao: "auto", hwdec: "no", logLevel: "warn")
        defer { engine.shutdown() }

        XCTAssertTrue(engine.isActive)
        let ao = engine.getPropertyString("ao") ?? ""
        XCTAssertTrue(
            ao.isEmpty,
            "ao='auto' must be dropped instead of handed to libmpv, got: \(ao)"
        )
    }

    /// Explicit driver names (the `"null"` used by headless tests) keep working.
    func testExplicitNullAudioDriverStillApplies() throws {
        let engine = try MPVPlayerEngine(vo: "null", ao: "null", hwdec: "no", logLevel: "warn")
        defer { engine.shutdown() }

        XCTAssertEqual(engine.getPropertyString("ao"), "null")
    }

    /// Opening a file must not produce libmpv's "audio driver 'auto'" init failure.
    func testPlayingMediaDoesNotLogAudioDriverAutoFailure() async throws {
        let mp4URL = try PlaybackTestMedia.makeTinyMP4(durationSeconds: 1.0)
        defer { try? FileManager.default.removeItem(at: mp4URL.deletingLastPathComponent()) }

        let engine = try MPVPlayerEngine(vo: "null", hwdec: "no", logLevel: "warn")
        defer { engine.shutdown() }

        let collector = MPVLogCollector()
        engine.onLog = { event in collector.append(event) }

        let loaded = expectation(description: "file loaded")
        let once = MPVFlag()
        engine.onSnapshot = { snap in
            if snap.duration > 0.5, once.setIfUnset() {
                loaded.fulfill()
            }
        }
        XCTAssertTrue(engine.open(url: mp4URL.path, autoPlay: true))
        await fulfillment(of: [loaded], timeout: 5.0)

        let lines = collector.joined()
        XCTAssertFalse(lines.contains("Audio output auto not found"), lines)
        XCTAssertFalse(lines.contains("Failed to initialize audio driver 'auto'"), lines)
        XCTAssertFalse(lines.contains("Could not open/initialize audio device"), lines)
    }

    /// The driver name must come from the observed `current-ao` property: a synchronous
    /// `mpv_get_property_string` right when `aid` shows up can still read nil, because
    /// libmpv has not finished opening the audio driver yet.
    func testCurrentAudioOutputIsObservedFromLibmpvAndResetOnStop() async throws {
        let wavURL = try makeTinyWAV()
        defer { try? FileManager.default.removeItem(at: wavURL.deletingLastPathComponent()) }

        let engine = try MPVPlayerEngine(vo: "null", ao: "null", hwdec: "no", logLevel: "warn")
        defer { engine.shutdown() }

        XCTAssertNil(engine.snapshot.currentAudioOutput, "no driver may be reported before a file loads")
        XCTAssertTrue(engine.open(url: wavURL.path, autoPlay: true))

        let observed = await waitUntil(timeoutSeconds: 5.0) {
            engine.snapshot.currentAudioOutput == "null"
        }
        XCTAssertTrue(
            observed,
            "current-ao observation never surfaced the driver, got: \(engine.snapshot.currentAudioOutput ?? "nil")"
        )

        XCTAssertTrue(engine.stop())
        let reset = await waitUntil(timeoutSeconds: 3.0) {
            engine.snapshot.currentAudioOutput == nil
        }
        XCTAssertTrue(
            reset,
            "stop() must clear the driver so it cannot leak into the next file, got: \(engine.snapshot.currentAudioOutput ?? "nil")"
        )
    }

    /// 16-bit mono PCM WAV (silent) so libmpv has a real audio track to open an audio output for.
    private func makeTinyWAV(durationSeconds: Double = 2.0) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_audio_ao_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("tone.wav")

        let sampleRate: UInt32 = 8_000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let bytesPerSample = Int(bitsPerSample / 8)
        let dataSize = UInt32(Int(Double(sampleRate) * durationSeconds) * Int(channels) * bytesPerSample)

        var data = Data()
        func appendASCII(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func appendLE32(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        func appendLE16(_ value: UInt16) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendLE32(36 + dataSize)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE32(16)
        appendLE16(1)
        appendLE16(channels)
        appendLE32(sampleRate)
        appendLE32(sampleRate * UInt32(channels) * UInt32(bytesPerSample))
        appendLE16(UInt16(Int(channels) * bytesPerSample))
        appendLE16(bitsPerSample)
        appendASCII("data")
        appendLE32(dataSize)
        data.append(Data(count: Int(dataSize)))
        try data.write(to: url)
        return url
    }

    private func waitUntil(timeoutSeconds: TimeInterval, condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }
}

private final class MPVLogCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ event: MPVLogEvent) {
        lock.lock()
        defer { lock.unlock() }
        lines.append(event.formattedLine)
    }

    func joined() -> String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }
}

private final class MPVFlag: @unchecked Sendable {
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
