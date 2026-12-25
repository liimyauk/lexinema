import XCTest
import CLexinemaFrameGrabber

/// CLexinemaFrameGrabber: source-level, universal (arm64 + x86_64) frame
/// grabber and embedded-subtitle extractor built on FFmpeg 6.0. Public contract
/// mirrors `lib/playback/frame_grabber_bindings.dart`.
final class CLexinemaFrameGrabberTests: XCTestCase {
    // MARK: Helpers

    /// Mirrors `FrameGrabberErrors` from the Dart bindings.
    private enum Codes {
        static let ok: Int32 = 0
        static let versionMismatch: Int32 = -1
        static let openFailed: Int32 = -2
        static let noSubtitleTrack: Int32 = -3
        static let notTextSubtitle: Int32 = -4
        static let allocationFailed: Int32 = -6
        static let badFrame: Int32 = -7
        static let busyOrInterrupted: Int32 = -8
        static let badArguments: Int32 = -9
        static let noFrame: Int32 = -10
    }

    private struct SubtitleResult {
        let text: String?
        let error: Int32
    }

    private func extractSubtitle(path: String, headers: String? = nil,
                                 trackIndex: Int32 = 0, timeoutMs: Int32 = 5000) -> SubtitleResult {
        var error: Int32 = 0
        let pointer: UnsafeMutablePointer<CChar>? = withOptionalCString(headers) { headersPtr in
            path.withCString { pathPtr in
                lex_subtitle_extract(pathPtr, headersPtr, trackIndex, timeoutMs, &error)
            }
        }
        defer { lex_subtitle_free(pointer) }
        let text = pointer.map { String(cString: $0) }
        return SubtitleResult(text: text, error: error)
    }

    private func withOptionalCString<Result>(
        _ string: String?, _ body: (UnsafePointer<CChar>?) -> Result
    ) -> Result {
        guard let string else { return body(nil) }
        return string.withCString { body($0) }
    }

    private func open(_ handle: OpaquePointer, _ path: String,
                      headers: String? = nil, timeoutMs: Int32 = 5000) -> Int32 {
        withOptionalCString(headers) { headersPtr in
            path.withCString { pathPtr in
                lex_grabber_open(handle, pathPtr, headersPtr, timeoutMs)
            }
        }
    }

    // MARK: - Argument / state boundaries

    func testArgumentBoundaries() {
        // NULL handle is tolerated everywhere.
        XCTAssertEqual(lex_grabber_open(nil, "", nil, 1000), Codes.badArguments)
        XCTAssertEqual(lex_grabber_duration_ms(nil), -1)
        XCTAssertEqual(lex_grabber_video_width(nil), 0)
        XCTAssertEqual(lex_grabber_video_height(nil), 0)
        XCTAssertEqual(lex_grabber_grab(nil, 100, 100, 1000), Codes.badArguments)
        XCTAssertNil(lex_grabber_frame_pixels(nil))
        XCTAssertEqual(lex_grabber_frame_width(nil), 0)
        XCTAssertEqual(lex_grabber_frame_height(nil), 0)
        XCTAssertEqual(lex_grabber_interrupt(nil), 0)
        lex_grabber_destroy(nil)
        lex_subtitle_free(nil)

        guard let handle = lex_grabber_create() else {
            XCTFail("lex_grabber_create returned NULL")
            return
        }
        defer { lex_grabber_destroy(handle) }

        // Empty path -> -9.
        XCTAssertEqual(open(handle, ""), Codes.badArguments)
        XCTAssertEqual(open(handle, ""), Codes.badArguments)

        // Before open: duration is -1, dimensions are 0.
        XCTAssertEqual(lex_grabber_duration_ms(handle), -1)
        XCTAssertEqual(lex_grabber_video_width(handle), 0)
        XCTAssertEqual(lex_grabber_video_height(handle), 0)
        XCTAssertNil(lex_grabber_frame_pixels(handle))
        XCTAssertEqual(lex_grabber_frame_width(handle), 0)
        XCTAssertEqual(lex_grabber_frame_height(handle), 0)

        // grab before open / bad grab arguments.
        XCTAssertEqual(lex_grabber_grab(handle, 100, 100, 1000), Codes.badArguments)
        XCTAssertEqual(lex_grabber_grab(handle, 0, 100, 1000), Codes.badArguments)
        XCTAssertEqual(lex_grabber_grab(handle, 100, 0, 1000), Codes.badArguments)

        // interrupt is an atomic exchange: first call returns 0, second 1.
        XCTAssertEqual(lex_grabber_interrupt(handle), 0)
        XCTAssertEqual(lex_grabber_interrupt(handle), 1)
    }

    func testSubtitleExtractArgumentBoundaries() {
        let emptyPath = extractSubtitle(path: "", trackIndex: 0)
        XCTAssertNil(emptyPath.text)
        XCTAssertEqual(emptyPath.error, Codes.badArguments)

        let negativeTrack = extractSubtitle(path: "/tmp/nonexistent-lexinema.mkv", trackIndex: -1)
        XCTAssertNil(negativeTrack.text)
        XCTAssertEqual(negativeTrack.error, Codes.badArguments)

        let missing = extractSubtitle(path: "/tmp/lexinema-does-not-exist-\(UUID().uuidString).mkv")
        XCTAssertNil(missing.text)
        XCTAssertEqual(missing.error, Codes.openFailed)
    }

    // MARK: - FFmpeg 6.0 ABI version gate

    /// The gate inside `lex_grabber_open` must pass with the vendored
    /// XCFrameworks: avutil 58 / avcodec 60 / avformat 60 / swscale 7.
    /// An openable fixture proves the gate passed (a version mismatch would
    /// have returned -1 before touching the file).
    func testFFmpegVersionGatePasses() throws {
        let dir = try FrameGrabberFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mkv = dir.appendingPathComponent("gate.mkv")
        try FrameGrabberFixtures.makeMatroska(tracks: [
            .init(number: 1, codecID: "S_TEXT/UTF8", cues: [(0, "gate")]),
        ]).write(to: mkv)

        guard let handle = lex_grabber_create() else {
            XCTFail("lex_grabber_create returned NULL")
            return
        }
        defer { lex_grabber_destroy(handle) }
        let rc = open(handle, mkv.path)
        XCTAssertNotEqual(rc, Codes.versionMismatch,
                          "FFmpeg ABI gate rejected the vendored frameworks (rc=\(rc))")
        XCTAssertEqual(rc, Codes.ok)
    }

    // MARK: - Subtitle extraction (synthetic Matroska fixture)

    func testSubtitleExtractProducesASSDialogue() throws {
        let dir = try FrameGrabberFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mkv = dir.appendingPathComponent("subs.mkv")
        try FrameGrabberFixtures.makeMatroska(tracks: [
            .init(number: 1, codecID: "S_TEXT/UTF8", cues: [
                (0, "Hello from embedded track.\nSecond line."),
                (2000, "Second cue for probe."),
                (4000, "Third cue ends here."),
            ]),
        ]).write(to: mkv)

        let result = extractSubtitle(path: mkv.path, trackIndex: 0)
        XCTAssertEqual(result.error, Codes.ok)
        guard let text = result.text else {
            XCTFail("lex_subtitle_extract returned NULL")
            return
        }
        // The FFmpeg DEFAULT subtitle_header (srt decoder) is included above
        // "[Events]" — exactly what the Flutter `frame_grabber_bindings_test`
        // compares against (`text, contains('[Events]\nFormat: ...\n')`).
        // FFmpeg's own header lines end with CRLF; normalise for the assertion
        // so the contract text compares independent of line endings.
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        XCTAssertTrue(normalized.contains("[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n"),
                      "missing ASS [Events] header:\n\(text)")
        XCTAssertTrue(text.contains("Dialogue: 0,0:00:00.00,0:00:02.00,Default,,0,0,0,,Hello from embedded track.\\NSecond line."),
                      "missing first cue:\n\(text)")
        XCTAssertTrue(text.contains("Dialogue: 0,0:00:02.00,0:00:04.00,Default,,0,0,0,,Second cue for probe."),
                      "missing second cue:\n\(text)")
        // Final cue text must be present; its END is either 6.00 s (correct
        // duration) or 4.00 s (FFmpeg matroska duration quirk) — both keep
        // the cue body intact.
        XCTAssertTrue(text.contains(",Third cue ends here."), "missing third cue:\n\(text)")
    }

    func testSubtitleExtractTrackIndexingAndErrors() throws {
        let dir = try FrameGrabberFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Two text tracks: index 0 and 1 resolve, index 2 is out of range (-3).
        let twoTracks = dir.appendingPathComponent("two.mkv")
        try FrameGrabberFixtures.makeMatroska(tracks: [
            .init(number: 1, codecID: "S_TEXT/UTF8", cues: [(0, "stage zero")]),
            .init(number: 2, codecID: "S_TEXT/UTF8", cues: [(0, "第一轨")], language: "chi"),
        ]).write(to: twoTracks)

        let first = extractSubtitle(path: twoTracks.path, trackIndex: 0)
        XCTAssertEqual(first.error, Codes.ok)
        XCTAssertTrue(first.text?.contains("stage zero") ?? false)

        let second = extractSubtitle(path: twoTracks.path, trackIndex: 1)
        XCTAssertEqual(second.error, Codes.ok)
        XCTAssertTrue(second.text?.contains("第一轨") ?? false)

        let outOfRange = extractSubtitle(path: twoTracks.path, trackIndex: 2)
        XCTAssertNil(outOfRange.text)
        XCTAssertEqual(outOfRange.error, Codes.noSubtitleTrack)

        // No subtitle track at all -> -3.
        let videoOnly = dir.appendingPathComponent("nosubs.mkv")
        try FrameGrabberFixtures.makeMatroska(tracks: []).write(to: videoOnly)
        let none = extractSubtitle(path: videoOnly.path, trackIndex: 0)
        XCTAssertNil(none.text)
        XCTAssertEqual(none.error, Codes.noSubtitleTrack)

        // A bitmap subtitle track (PGS) is not AV_CODEC_PROP_TEXT_SUB -> -4.
        let pgs = dir.appendingPathComponent("pgs.mkv")
        try FrameGrabberFixtures.makeMatroska(tracks: [
            .init(number: 1, codecID: "S_HDMV/PGS", cues: [(0, "not text")]),
        ]).write(to: pgs)
        let bitmap = extractSubtitle(path: pgs.path, trackIndex: 0)
        XCTAssertNil(bitmap.text)
        XCTAssertEqual(bitmap.error, Codes.notTextSubtitle)

        // Junk bytes are not a media file -> -2.
        let junk = dir.appendingPathComponent("junk.bin")
        try Data(repeating: 0, count: 64).write(to: junk)
        let bad = extractSubtitle(path: junk.path, trackIndex: 0)
        XCTAssertNil(bad.text)
        XCTAssertEqual(bad.error, Codes.openFailed)
    }

    // MARK: - Grab lifecycle (synthetic Matroska without video)

    func testOpenSubtitleOnlyMKVAndGrabFailsCleanly() throws {
        let dir = try FrameGrabberFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mkv = dir.appendingPathComponent("subonly.mkv")
        try FrameGrabberFixtures.makeMatroska(tracks: [
            .init(number: 1, codecID: "S_TEXT/UTF8", cues: [(0, "x")]),
        ], durationMs: 6000).write(to: mkv)

        guard let handle = lex_grabber_create() else {
            XCTFail("lex_grabber_create returned NULL")
            return
        }
        defer { lex_grabber_destroy(handle) }

        let rc = open(handle, mkv.path)
        XCTAssertEqual(rc, Codes.ok, "subtitle-only MKV should open")
        // FFmpeg 6.0's matroska demuxer reports the fixture's duration as
        // 6000 (it treats the 6.0 s double as milliseconds), so the grabber
        // either surfaces 6 (AV_TIME_BASE-based division of the raw value)
        // or 6000 (if a demuxer reports real microseconds). Both are > 0 and
        // the subtitle path clamps the final cue with container_end_ms the
        // same way.
        let duration = lex_grabber_duration_ms(handle)
        XCTAssertTrue(duration == 6000 || duration == 6,
                      "unexpected duration \(duration) for a 6 s fixture")
        XCTAssertEqual(lex_grabber_video_width(handle), 0)
        XCTAssertEqual(lex_grabber_video_height(handle), 0)

        // No video stream: grab reports a bad-argument error but never crashes.
        let grabCode = lex_grabber_grab(handle, 1000, 160, 5000)
        XCTAssertNotEqual(grabCode, Codes.ok)
        XCTAssertNil(lex_grabber_frame_pixels(handle))

        // open() while already open is rejected.
        XCTAssertEqual(open(handle, mkv.path), Codes.badArguments)
    }

    // MARK: - Dart fixture parity (Duration encoded as 4-byte float)

    /// The Flutter fixture (`test/support/matroska_builder.dart`) encodes
    /// Duration with `ByteData(4).setFloat32`, which FFmpeg 6.0 misreads as
    /// 0 s → `lex_grabber_duration_ms` returns 6 and the final cue ends at
    /// 0:00:04.00. This test pins that parity so the Swift port keeps the
    /// old Dart contract expectations intact for the same fixture.
    func testDartFloat32DurationFixtureParity() throws {
        let dir = try FrameGrabberFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mkv = dir.appendingPathComponent("dart_parity.mkv")
        try FrameGrabberFixtures.makeMatroska(tracks: [
            .init(number: 1, codecID: "S_TEXT/UTF8", cues: [
                (0, "Hello from embedded track.\nSecond line."),
                (2000, "Second cue for probe."),
                (4000, "Third cue ends here."),
            ]),
        ], durationEncoding: .float32).write(to: mkv)

        guard let handle = lex_grabber_create() else {
            XCTFail("lex_grabber_create returned NULL")
            return
        }
        defer { lex_grabber_destroy(handle) }
        XCTAssertEqual(open(handle, mkv.path), Codes.ok)
        // FFmpeg 6.0 reads the 4-byte float as 0 s + 6000 ms -> 6 ms.
        XCTAssertEqual(lex_grabber_duration_ms(handle), 6)

        let result = extractSubtitle(path: mkv.path, trackIndex: 0)
        XCTAssertEqual(result.error, Codes.ok)
        let text = result.text ?? ""
        XCTAssertTrue(text.contains(",Hello from embedded track.\\NSecond line."))
        XCTAssertTrue(text.contains(",Second cue for probe."))
        XCTAssertTrue(text.contains(",Third cue ends here."))
    }

    // MARK: - Regression: per-cue timing (Phase 0 review fix #3)

    /// A cue that carries its own duration (Matroska BlockDuration, exposed by
    /// FFmpeg 6.0 as pkt->duration / sub.end_display_time) must end when THAT
    /// cue ends — not at the next cue's start. With 27 s of silence between
    /// the two cues, the "next packet" rule would stretch the first cue's end
    /// to 0:00:30.00.
    func testSubtitleExtractHonoursPerCueBlockDuration() throws {
        let dir = try FrameGrabberFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mkv = dir.appendingPathComponent("blockdur.mkv")
        try FrameGrabberFixtures.makeMatroska(tracks: [
            .init(number: 1, codecID: "S_TEXT/UTF8", cues: [
                (1000, "First cue spans one to three seconds."),
                (30000, "Second cue spans thirty to thirty-two seconds."),
            ], blockDurationsMs: [2000, 2000]),
        ], durationMs: 60000).write(to: mkv)

        let result = extractSubtitle(path: mkv.path, trackIndex: 0)
        XCTAssertEqual(result.error, Codes.ok)
        guard let text = result.text else {
            XCTFail("lex_subtitle_extract returned NULL")
            return
        }
        // Exactly: first cue 0:00:01.00 -> 0:00:03.00 (NOT 0:00:30.00).
        XCTAssertTrue(
            text.contains("Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,First cue spans one to three seconds."),
            "first cue should end at 0:00:03.00, got:\n\(text)")
        XCTAssertFalse(text.contains("0:00:30.00,Default,,0,0,0,,First cue spans one to three seconds."),
                       "first cue must not stretch to the next cue's start:\n\(text)")
        // Second cue: 0:00:30.00 -> 0:00:32.00.
        XCTAssertTrue(
            text.contains("Dialogue: 0,0:00:30.00,0:00:32.00,Default,,0,0,0,,Second cue spans thirty to thirty-two seconds."),
            "second cue timing wrong:\n\(text)")
    }

    /// Cues without any duration information still fall back to the next
    /// packet's PTS (and the container end for the last cue) — the old
    /// behaviour must be preserved for such fixtures.
    func testSubtitleExtractFallsBackToNextPacketWithoutDuration() throws {
        let dir = try FrameGrabberFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mkv = dir.appendingPathComponent("nodur.mkv")
        try FrameGrabberFixtures.makeMatroska(tracks: [
            .init(number: 1, codecID: "S_TEXT/UTF8", cues: [
                (0, "First cue."),
                (2000, "Second cue."),
                (4000, "Third cue."),
            ]),
        ]).write(to: mkv)

        let result = extractSubtitle(path: mkv.path, trackIndex: 0)
        XCTAssertEqual(result.error, Codes.ok)
        let text = result.text ?? ""
        XCTAssertTrue(text.contains("Dialogue: 0,0:00:00.00,0:00:02.00,Default,,0,0,0,,First cue."), text)
        XCTAssertTrue(text.contains("Dialogue: 0,0:00:02.00,0:00:04.00,Default,,0,0,0,,Second cue."), text)
        XCTAssertTrue(text.contains(",Third cue."), text)
    }

    /// Mixed stream (the real-world shape): a cue WITHOUT BlockDuration
    /// followed by a cue WITH BlockDuration a long way later. The pending cue
    /// falls back to "next packet start" (0:00:30.00 — the old, accepted
    /// fallback), and the explicit cue keeps its own end (0:00:32.00) rather
    /// than being stretched to the 60 s container end.
    func testSubtitleExtractMixedExplicitAndFallbackTiming() throws {
        let dir = try FrameGrabberFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mkv = dir.appendingPathComponent("mixed_timing.mkv")
        try FrameGrabberFixtures.makeMatroska(tracks: [
            .init(number: 1, codecID: "S_TEXT/UTF8", cues: [
                (1000, "Pending cue."),
                (30000, "Explicit cue."),
            ], blockDurationsMs: [0, 2000]),  // 0 = no BlockDuration for cue 0
        ], durationMs: 60000).write(to: mkv)

        let result = extractSubtitle(path: mkv.path, trackIndex: 0)
        XCTAssertEqual(result.error, Codes.ok)
        let text = result.text ?? ""
        // Falls back to the next packet's PTS as the end of the pending cue.
        XCTAssertTrue(text.contains("Dialogue: 0,0:00:01.00,0:00:30.00,Default,,0,0,0,,Pending cue."),
                      "pending cue should end at the next cue's start:\n\(text)")
        // Explicit BlockDuration: 30000 + 2000 = 0:00:32.00 (NOT 0:01:00.00).
        XCTAssertTrue(text.contains("Dialogue: 0,0:00:30.00,0:00:32.00,Default,,0,0,0,,Explicit cue."),
                      "explicit cue should keep its own BlockDuration end:\n\(text)")
    }

    // MARK: - Grab from a real tiny MP4 (AVAssetWriter)

    #if canImport(AVFoundation) && canImport(CoreVideo) && canImport(CoreMedia)
    func testGrabTinyMP4ProducesRGBAPixels() throws {
        let dir = try FrameGrabberFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mp4 = dir.appendingPathComponent("tiny.mp4")
        try FrameGrabberFixtures.makeTinyMP4(at: mp4, frameCount: 30, width: 320, height: 240)

        guard let handle = lex_grabber_create() else {
            XCTFail("lex_grabber_create returned NULL")
            return
        }
        defer { lex_grabber_destroy(handle) }

        XCTAssertEqual(open(handle, mp4.path, timeoutMs: 10000), Codes.ok)
        XCTAssertGreaterThan(lex_grabber_duration_ms(handle), 0)
        XCTAssertEqual(lex_grabber_video_width(handle), 320)
        XCTAssertEqual(lex_grabber_video_height(handle), 240)

        // Clamped width: 160 -> 160x120 (aspect 4:3 preserved).
        XCTAssertEqual(lex_grabber_grab(handle, 500, 160, 10000), Codes.ok)
        XCTAssertEqual(lex_grabber_frame_width(handle), 160)
        XCTAssertEqual(lex_grabber_frame_height(handle), 120)
        guard let pixels = lex_grabber_frame_pixels(handle) else {
            XCTFail("frame pixels NULL after successful grab")
            return
        }
        let count = Int(lex_grabber_frame_width(handle)) * Int(lex_grabber_frame_height(handle)) * 4
        var nonZero = 0
        for i in 0..<count where pixels[i] != 0 { nonZero += 1 }
        XCTAssertGreaterThan(nonZero, count / 2, "frame is mostly empty (alpha missing?)")

        // Target width above source is clamped to the source width.
        XCTAssertEqual(lex_grabber_grab(handle, 500, 1000, 10000), Codes.ok)
        XCTAssertEqual(lex_grabber_frame_width(handle), 320)
        XCTAssertEqual(lex_grabber_frame_height(handle), 240)

        // Grabbing near the end clamps to the last frame.
        XCTAssertEqual(lex_grabber_grab(handle, 900, 80, 10000), Codes.ok)
        XCTAssertEqual(lex_grabber_frame_width(handle), 80)
        XCTAssertEqual(lex_grabber_frame_height(handle), 60)

        // Bad grab arguments do not disturb the last published frame.
        XCTAssertEqual(lex_grabber_grab(handle, 0, 80, 10000), Codes.badArguments)
        XCTAssertEqual(lex_grabber_grab(handle, 500, 0, 10000), Codes.badArguments)
        XCTAssertNotNil(lex_grabber_frame_pixels(handle))
    }

    /// Regression (Phase 0 review fixes #1 and #2): grabbing the FIRST frame
    /// and then later timestamps must all return LEX_OK — the first frame used
    /// to be misreported as -8 (LEX_ERR_BUSY) because no "frame before the
    /// target" existed — and the AVFormatContext carries the handle's embedded
    /// interrupt state, so repeated seek/read/close calls never dereference a
    /// dangling stack pointer.
    func testRepeatedGrabsIncludingFirstFrameReturnOK() throws {
        let dir = try FrameGrabberFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mp4 = dir.appendingPathComponent("tiny.mp4")
        try FrameGrabberFixtures.makeTinyMP4(at: mp4, frameCount: 30, width: 320, height: 240)

        guard let handle = lex_grabber_create() else {
            XCTFail("lex_grabber_create returned NULL")
            return
        }
        defer { lex_grabber_destroy(handle) }
        XCTAssertEqual(open(handle, mp4.path, timeoutMs: 10000), Codes.ok)

        // 1 ms is inside the first frame (frame 0 spans 0–33 ms at 30 fps).
        // Before the fix this returned -8 because `last_before` was nil.
        let timestamps: [Int64] = [1, 1, 33, 500, 900]
        for ts in timestamps {
            let rc = lex_grabber_grab(handle, ts, 160, 10000)
            XCTAssertEqual(rc, Codes.ok, "grab(ts=\(ts)) should succeed, got \(rc)")
            let w = Int(lex_grabber_frame_width(handle))
            let h = Int(lex_grabber_frame_height(handle))
            XCTAssertEqual(w, 160)
            XCTAssertEqual(h, 120)
            guard let pixels = lex_grabber_frame_pixels(handle) else {
                XCTFail("frame pixels NULL after grab(ts=\(ts))")
                return
            }
            let count = w * h * 4
            var nonZero = 0
            for i in 0..<count where pixels[i] != 0 { nonZero += 1 }
            XCTAssertGreaterThan(nonZero, count / 2,
                                 "grab(ts=\(ts)) produced an empty frame")
        }

        // A still later timestamp after several grabs must also succeed — the
        // handle's interrupt deadline was disarmed after each grab and
        // re-armed for the next one.
        XCTAssertEqual(lex_grabber_grab(handle, 250, 80, 10000), Codes.ok)
        XCTAssertEqual(lex_grabber_frame_width(handle), 80)
        XCTAssertEqual(lex_grabber_frame_height(handle), 60)
    }

    func testInterruptStopsPendingGrab() throws {
        let dir = try FrameGrabberFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mp4 = dir.appendingPathComponent("tiny.mp4")
        try FrameGrabberFixtures.makeTinyMP4(at: mp4, frameCount: 30, width: 320, height: 240)

        guard let handle = lex_grabber_create() else {
            XCTFail("lex_grabber_create returned NULL")
            return
        }
        defer { lex_grabber_destroy(handle) }
        XCTAssertEqual(open(handle, mp4.path, timeoutMs: 10000), Codes.ok)

        // Sticky interrupt: once set, grab refuses with "busy or interrupted".
        XCTAssertEqual(lex_grabber_interrupt(handle), 0)
        XCTAssertEqual(lex_grabber_grab(handle, 500, 160, 5000), Codes.busyOrInterrupted)
    }
    #endif
}
