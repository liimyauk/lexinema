import Foundation
#if canImport(AVFoundation)
import AVFoundation
import CoreMedia
import CoreVideo
#endif

/// Test fixtures for the frame grabber / subtitle extractor tests.
///
/// - `makeMatroska`: a hand-written EBML/Matroska builder mirroring the
///   Flutter-side `test/support/matroska_builder.dart` (no FFmpeg dependency).
/// - `makeTinyMP4`: an AVAssetWriter-generated 320x240 H.264 clip with 30
///   frames of a moving colour gradient (1 second at 30 fps).
enum FrameGrabberFixtures {
    // MARK: - Matroska builder

    private static func vint(_ value: Int) -> [UInt8] {
        for n in 1...8 {
            let limit = (1 << (7 * n)) - 1
            if value < limit {
                let marked = (1 << (7 * n)) | value
                return (0..<n).map { UInt8((marked >> (8 * (n - 1 - $0))) & 0xFF) }
            }
        }
        fatalError("vint too large")
    }

    private static func uintBytes(_ value: Int) -> [UInt8] {
        var n = 1
        while value >= (1 << (8 * n)) { n += 1 }
        return (0..<n).map { UInt8((value >> (8 * (n - 1 - $0))) & 0xFF) }
    }

    private static func idBytes(_ id: Int) -> [UInt8] {
        let n = (id.bitLength + 7) / 8
        return (0..<n).map { UInt8((id >> (8 * (n - 1 - $0))) & 0xFF) }
    }

    private static func el(_ id: Int, _ payload: [UInt8]) -> [UInt8] {
        idBytes(id) + vint(payload.count) + payload
    }

    private static func els(_ id: Int, _ children: [[UInt8]]) -> [UInt8] {
        el(id, children.flatMap { $0 })
    }

    private static func u(_ id: Int, _ value: Int) -> [UInt8] { el(id, uintBytes(value)) }

    private static func s(_ id: Int, _ text: String) -> [UInt8] { el(id, Array(text.utf8)) }

    struct MkvTrack {
        var number: Int
        var codecID: String
        var cues: [(Int, String)] = []      // (relative ms, text)
        var name: String? = nil
        var language: String? = nil
        var codecPrivate: [UInt8]? = nil
        /// Optional per-cue BlockDuration in milliseconds (Matroska
        /// BlockGroup + BlockDuration element). Parallel to `cues`; nil entries
        /// (or a shorter array) mean "no BlockDuration" for that cue, so the
        /// fixture exercises the next-packet fallback timing path.
        var blockDurationsMs: [Int]? = nil
    }

    /// How the `Duration` element (0x4489) is encoded.
    enum DurationEncoding {
        /// EBML spec: big-endian 8-byte double (FFmpeg 6.0 reads it as ms/s).
        case double
        /// The Flutter Dart fixture's `ByteData(4).setFloat32` form: a 4-byte
        /// float. FFmpeg 6.0's Matroska demuxer expects a double and misreads
        /// it as 0 s, so `lex_grabber_duration_ms` reports 6 (ms) and the
        /// last subtitle cue ends at its own start time. Kept as a parity
        /// test for the old Dart expectations.
        case float32
    }

    static func makeMatroska(tracks: [MkvTrack], durationMs: Int = 6000,
                             durationEncoding: DurationEncoding = .double) -> Data {
        let header = els(0x1A45DFA3, [
            u(0x4286, 1), u(0x42F7, 1), u(0x42F2, 4), u(0x42F3, 8),
            s(0x4282, "matroska"), u(0x4287, 4), u(0x4285, 2),
        ])

        // Duration (Element ID 0x4489) is a big-endian EBML float in seconds;
        // EBML allows both 4-byte float and 8-byte double. FFmpeg 6.0's
        // Matroska demuxer only reads the 8-byte double correctly.
        let durationBytes: [UInt8]
        switch durationEncoding {
        case .double:
            let duration = Double(durationMs) / 1000.0
            let bits = duration.bitPattern
            durationBytes = (0..<8).map { UInt8((bits >> (8 * (7 - $0))) & 0xFF) }
        case .float32:
            var bits = (Float(durationMs) / 1000.0).bitPattern
            durationBytes = withUnsafeBytes(of: &bits) { Array($0.reversed()) }
        }
        let info = els(0x1549A966, [
            u(0x2AD7B1, 1_000_000), el(0x4489, durationBytes),
            s(0x4D80, "lexinema"), s(0x5741, "lexinema"),
        ])

        var entries: [[UInt8]] = []
        for t in tracks {
            var entry: [[UInt8]] = [
                u(0xD7, t.number), u(0x73C5, t.number), u(0x83, 17), s(0x86, t.codecID),
                els(0xE0, [u(0xB0, 320), u(0xBA, 240)]),
            ]
            if let name = t.name { entry.append(s(0x536E, name)) }
            if let language = t.language { entry.append(s(0x22B59C, language)) }
            if let privateData = t.codecPrivate { entry.append(el(0x63A2, privateData)) }
            entries.append(el(0xAE, entry.flatMap { $0 }))
        }
        let tracksElement = el(0x1654AE6B, entries.flatMap { $0 })

        var clusterChildren: [[UInt8]] = [u(0xE7, 0)]
        for t in tracks {
            for (index, cue) in t.cues.enumerated() {
                let (ts, text) = cue
                var blockPayload: [UInt8] = [UInt8(0x80 | t.number)]
                blockPayload += [UInt8((ts >> 8) & 0xFF), UInt8(ts & 0xFF)] // int16 relative timestamp
                let durationMs = t.blockDurationsMs.flatMap { $0.indices.contains(index) ? $0[index] : nil }
                if let durationMs {
                    // BlockGroup (0xA0): Block (0xA1, flags without keyframe bit)
                    // + BlockDuration (0x9B) in TimecodeScale units (ms).
                    blockPayload.append(0x00) // flags: no keyframe bit for block-group blocks
                    blockPayload += Array(text.utf8)
                    let block = el(0xA1, blockPayload)
                    let blockDuration = u(0x9B, durationMs)
                    clusterChildren.append(el(0xA0, block + blockDuration))
                } else {
                    blockPayload.append(0x80) // SimpleBlock keyframe flag
                    blockPayload += Array(text.utf8)
                    clusterChildren.append(el(0xA3, blockPayload))
                }
            }
        }
        let cluster = el(0x1F43B675, clusterChildren.flatMap { $0 })
        let segment = el(0x18538067, info + tracksElement + cluster)
        return Data(header + segment)
    }

    // MARK: - Tiny MP4 (AVAssetWriter)

    #if canImport(AVFoundation) && canImport(CoreVideo) && canImport(CoreMedia)
    /// Generates a 320x240 H.264 MP4 with `frameCount` frames at 30 fps.
    /// Each frame is a horizontal colour gradient whose red channel steps with
    /// the frame index, so consecutive frames differ. Synchronous on purpose:
    /// the completion handler is awaited with a semaphore.
    static func makeTinyMP4(at url: URL, frameCount: Int = 30, width: Int = 320, height: Int = 240) throws {
        try? FileManager.default.removeItem(at: url)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let bufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input, sourcePixelBufferAttributes: bufferAttributes)
        guard writer.canAdd(input) else {
            throw NSError(domain: "FrameGrabberFixtures", code: 1)
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "FrameGrabberFixtures", code: 2)
        }
        writer.startSession(atSourceTime: .zero)

        guard let pool = adaptor.pixelBufferPool else {
            throw NSError(domain: "FrameGrabberFixtures", code: 3)
        }
        for i in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                usleep(1000)
            }
            var maybeBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &maybeBuffer)
            guard let buffer = maybeBuffer else {
                throw NSError(domain: "FrameGrabberFixtures", code: 4)
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let stride = CVPixelBufferGetBytesPerRow(buffer)
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                for y in 0..<height {
                    let row = bytes + y * stride
                    for x in 0..<width {
                        let p = row + x * 4
                        p[0] = UInt8((i * 8) & 0xFF)      // blue
                        p[1] = 0                          // green
                        p[2] = UInt8((x * 255) / max(1, width - 1)) // red
                        p[3] = 255                        // alpha
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let pts = CMTime(value: CMTimeValue(i), timescale: 30)
            guard adaptor.append(buffer, withPresentationTime: pts) else {
                throw writer.error ?? NSError(domain: "FrameGrabberFixtures", code: 5)
            }
        }
        input.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        semaphore.wait()
        if writer.status != .completed {
            throw writer.error ?? NSError(domain: "FrameGrabberFixtures", code: 6)
        }
    }
    #endif

    /// Unique temporary directory for one test run.
    static func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-cinterop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

private extension Int {
    var bitLength: Int { self == 0 ? 0 : (64 - self.leadingZeroBitCount) }
}
