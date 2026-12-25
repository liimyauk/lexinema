import Foundation
import LexinemaCore
import XCTest
@testable import LexinemaPlayback

/// Minimal EBML/Matroska binary builder for testing `MkvSubtitleIndex`.
enum SyntheticMatroskaBuilder {
    static func vint(_ value: Int) -> [UInt8] {
        for n in 1...8 {
            let limit = (1 << (7 * n)) - 1
            if value < limit {
                let marked = (1 << (7 * n)) | value
                return (0..<n).map { UInt8((marked >> (8 * (n - 1 - $0))) & 0xFF) }
            }
        }
        fatalError("vint overflow")
    }

    static func uintBytes(_ value: Int) -> [UInt8] {
        var n = 1
        while value >= (1 << (8 * n)) { n += 1 }
        return (0..<n).map { UInt8((value >> (8 * (n - 1 - $0))) & 0xFF) }
    }

    static func idBytes(_ id: Int) -> [UInt8] {
        let n = (id.bitWidth - id.leadingZeroBitCount + 7) / 8
        return (0..<max(1, n)).map { UInt8((id >> (8 * (max(1, n) - 1 - $0))) & 0xFF) }
    }

    static func el(_ id: Int, _ payload: [UInt8]) -> [UInt8] {
        idBytes(id) + vint(payload.count) + payload
    }

    static func els(_ id: Int, _ children: [[UInt8]]) -> [UInt8] {
        el(id, children.flatMap { $0 })
    }

    static func u(_ id: Int, _ value: Int) -> [UInt8] { el(id, uintBytes(value)) }
    static func s(_ id: Int, _ text: String) -> [UInt8] { el(id, Array(text.utf8)) }

    struct TrackSpec {
        let number: Int
        let type: Int
        let codecId: String
        var language: String? = nil
        var languageIetf: String? = nil
        var name: String? = nil
        var isDefault: Bool = false
        var isForced: Bool = false
    }

    struct CueSpec {
        let trackNumber: Int
        let relMs: Int
        let text: String
        var useBlockGroup: Bool = false
        var flags: UInt8 = 0
    }

    static func build(tracks: [TrackSpec], clusterTimecodeMs: Int = 1000, cues: [CueSpec] = []) -> Data {
        let header = els(0x1A45DFA3, [
            u(0x4286, 1), u(0x42F7, 1), u(0x42F2, 4), u(0x42F3, 8),
            s(0x4282, "matroska"), u(0x4287, 4), u(0x4285, 2),
        ])

        var trackEntries: [[UInt8]] = []
        for t in tracks {
            var fields: [[UInt8]] = [
                u(0xD7, t.number),
                u(0x83, t.type),
                s(0x86, t.codecId),
            ]
            if let lang = t.language { fields.append(s(0x22B59C, lang)) }
            if let ietf = t.languageIetf { fields.append(s(0x22B59D, ietf)) }
            if let name = t.name { fields.append(s(0x536E, name)) }
            if t.isDefault { fields.append(u(0x88, 1)) }
            if t.isForced { fields.append(u(0x55AA, 1)) }
            trackEntries.append(el(0xAE, fields.flatMap { $0 }))
        }
        let tracksEl = el(0x1654AE6B, trackEntries.flatMap { $0 })

        var clusterChildren: [[UInt8]] = [u(0xE7, clusterTimecodeMs)]
        for c in cues {
            let signed = UInt16(bitPattern: Int16(c.relMs))
            var payload = vint(c.trackNumber)
            payload.append(UInt8((signed >> 8) & 0xFF))
            payload.append(UInt8(signed & 0xFF))
            payload.append(c.flags)
            payload.append(contentsOf: Array(c.text.utf8))
            if c.useBlockGroup {
                clusterChildren.append(els(0xA0, [el(0xA1, payload)]))
            } else {
                clusterChildren.append(el(0xA3, payload))
            }
        }
        let clusterEl = els(0x1F43B675, clusterChildren)
        let segmentEl = els(0x18538067, [tracksEl, clusterEl])
        return Data(header + segmentEl)
    }
}

final class SubtitlesAndMkvTests: XCTestCase {
    // MARK: - SubtitleParsers

    func testParseSrtPreservesNumericDialogueAndStripsIndices() {
        let srt = """
        \u{FEFF}1\r
        00:00:01,250 --> 00:00:03,500\r
        Hello <i>world</i>\r
        Line two\r
        \r
        2\r
        00:00:04,000 --> 00:00:06,000\r
        1984\r
        \r
        3\r
        00:00:07,000 --> 00:00:09,000\r
        Final line\r
        """
        let cues = SubtitleParsers.parseSrt(srt)
        XCTAssertEqual(cues.count, 3)
        XCTAssertEqual(cues[0].startMs, 1250)
        XCTAssertEqual(cues[0].endMs, 3500)
        XCTAssertEqual(cues[0].plainText, "Hello world\nLine two")
        XCTAssertEqual(cues[1].text, "1984")
        XCTAssertEqual(cues[2].text, "Final line")
    }

    func testParseVttStripsHeaderNotesAndCueSettings() {
        let vtt = """
        WEBVTT

        NOTE This is a comment

        STYLE
        ::cue { color: white; }

        00:00:02.000 --> 00:00:04.500 align:start position:10%
        Welcome to Lexinema
        """
        let cues = SubtitleParsers.parseVtt(vtt)
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues[0].startMs, 2000)
        XCTAssertEqual(cues[0].endMs, 4500)
        XCTAssertEqual(cues[0].text, "Welcome to Lexinema")
    }

    func testParseAssStripsOverrideTagsAndNormalizesBreaks() {
        let ass = """
        [Script Info]
        Title: Sample
        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:05.12,0:00:08.50,Default,,0,0,0,,{\\an8\\c&HFFFFFF&}Hello, world!\\NSecond line\\hhere
        """
        let cues = SubtitleParsers.parseAss(ass)
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues[0].startMs, 5120)
        XCTAssertEqual(cues[0].endMs, 8500)
        XCTAssertEqual(cues[0].text, "Hello, world!\nSecond line here")
    }

    func testParseSubtitleDispatchAndCueAtBinarySearch() {
        let ass = "Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,ASS line"
        XCTAssertEqual(parseSubtitle(path: "movie.ass", content: ass).count, 1)
        XCTAssertEqual(parseSubtitle(path: nil, content: ass).first?.text, "ASS line")

        let cues = [
            SubtitleCue(startMs: 1000, endMs: 2000, text: "A"),
            SubtitleCue(startMs: 5000, endMs: 6000, text: "B"),
            SubtitleCue(startMs: 10000, endMs: 12000, text: "C"),
        ]
        XCTAssertNil(cueAt(cues, positionMs: 500))
        XCTAssertEqual(cueAt(cues, positionMs: 1500)?.text, "A")
        XCTAssertNil(cueAt(cues, positionMs: 3000))
        XCTAssertEqual(cueAt(cues, positionMs: 5500)?.text, "B")
        XCTAssertEqual(cueAt(cues, positionMs: 12000)?.text, "C")
        XCTAssertNil(cueAt(cues, positionMs: 15000))
    }

    // MARK: - IndexedSubtitleCues

    func testIndexedSubtitleTrackLabelsAndSorting() {
        let t1 = IndexedSubtitleTrack(trackNumber: 3, subtitleOrdinal: 0, codecId: IndexedSubtitleTrack.utf8Codec, language: "eng", languageIetf: "en-US", name: "English SDH")
        XCTAssertEqual(t1.label, "English SDH · en-US")
        XCTAssertTrue(t1.isTextSubtitleCodec)

        let t2 = IndexedSubtitleTrack(trackNumber: 4, subtitleOrdinal: 1, codecId: IndexedSubtitleTrack.assCodec)
        XCTAssertFalse(t2.label.isEmpty)

        let indexed = IndexedSubtitleCues.sampled(track: t1, parsed: [
            SubtitleCue(startMs: 5000, endMs: 7000, text: "Second"),
            SubtitleCue(startMs: 1000, endMs: 2000, text: "First"),
        ])
        XCTAssertEqual(indexed.cues.map(\.text), ["First", "Second"])
        XCTAssertEqual(indexed.cueAt(positionMs: 1500)?.text, "First")
        XCTAssertEqual(indexed.cueAt(positionSeconds: 6.0)?.text, "Second")
    }

    // MARK: - MkvSubtitleIndex

    func testMkvSubtitleIndexEnumeratesOnlyTextTracksAndSamplesCues() async throws {
        let mkv = SyntheticMatroskaBuilder.build(
            tracks: [
                .init(number: 1, type: 1, codecId: "V_MPEG4/ISO/AVC"),
                .init(number: 2, type: 17, codecId: "S_HDMV/PGS", language: "eng"), // bitmap sub ignored
                .init(number: 3, type: 17, codecId: "S_TEXT/UTF8", language: "eng", languageIetf: "en-US", name: "Main", isDefault: true),
                .init(number: 4, type: 17, codecId: "S_TEXT/ASS", language: "chi", name: "CHS", isForced: true),
            ],
            clusterTimecodeMs: 2000,
            cues: [
                .init(trackNumber: 1, relMs: 0, text: "VIDEO_BYTES"),
                .init(trackNumber: 3, relMs: 500, text: "Hello from SimpleBlock"),
                .init(trackNumber: 3, relMs: 1500, text: "Laced ignored", flags: 0x02),
                .init(trackNumber: 3, relMs: 2500, text: "Hello from BlockGroup", useBlockGroup: true),
                .init(trackNumber: 4, relMs: 1000, text: "0,Default,,0,0,0,,{\\i1}你好世界"),
            ]
        )

        let index = try await MkvSubtitleIndex.open(data: mkv)
        XCTAssertEqual(index.tracks.count, 2)
        XCTAssertEqual(index.tracks[0].trackNumber, 3)
        XCTAssertEqual(index.tracks[0].subtitleOrdinal, 0)
        XCTAssertEqual(index.tracks[0].languageIetf, "en-US")
        XCTAssertTrue(index.tracks[0].isDefault)
        XCTAssertEqual(index.tracks[1].trackNumber, 4)
        XCTAssertEqual(index.tracks[1].subtitleOrdinal, 1)
        XCTAssertTrue(index.tracks[1].isForced)

        let utf8Cues = try await index.sampleCues(track: index.tracks[0])
        XCTAssertEqual(utf8Cues.cues.count, 2)
        XCTAssertEqual(utf8Cues.cues[0].startMs, 2500)
        XCTAssertEqual(utf8Cues.cues[0].text, "Hello from SimpleBlock")
        XCTAssertEqual(utf8Cues.cues[1].startMs, 4500)
        XCTAssertEqual(utf8Cues.cues[1].text, "Hello from BlockGroup")

        let limited = try await index.sampleCues(track: index.tracks[0], maxCues: 1)
        XCTAssertEqual(limited.cues.count, 1)

        let assCues = try await index.sampleCues(track: index.tracks[1])
        XCTAssertEqual(assCues.cues.count, 1)
        XCTAssertEqual(assCues.cues[0].startMs, 3000)
        XCTAssertEqual(assCues.cues[0].text, "你好世界")
    }

    func testMkvSubtitleIndexFromFileAndRejectsInvalidData() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_mkv_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("sample.mkv")
        let mkv = SyntheticMatroskaBuilder.build(
            tracks: [.init(number: 1, type: 17, codecId: "S_TEXT/WEBVTT", language: "jpn")],
            clusterTimecodeMs: 0,
            cues: [.init(trackNumber: 1, relMs: 1200, text: "こんにちは")]
        )
        try mkv.write(to: fileURL)

        let index = try await MkvSubtitleIndex.open(path: fileURL.path)
        XCTAssertEqual(index.tracks.count, 1)
        let sampled = try await index.sampleCues(track: index.tracks[0])
        XCTAssertEqual(sampled.cues.first?.text, "こんにちは")

        do {
            _ = try await MkvSubtitleIndex.open(data: Data("not matroska".utf8))
            XCTFail("Expected MkvSubtitleIndexError")
        } catch is MkvSubtitleIndexError {
            // Expected.
        }
    }
}
