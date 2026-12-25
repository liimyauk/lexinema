import Foundation

/// Random-access byte source abstraction so `MkvSubtitleIndex` can index local files,
/// in-memory fixtures, or remote range-backed streams.
public protocol RandomAccessReader: Sendable {
    var length: Int { get }
    func read(at offset: Int, count: Int) async throws -> Data
    func close() async
}

/// Local file-backed `RandomAccessReader`.
public final class FileRandomAccessReader: RandomAccessReader, @unchecked Sendable {
    private let handle: FileHandle
    public let length: Int
    private let lock = NSLock()
    private var closed = false

    public init(path: String) throws {
        guard FileManager.default.fileExists(atPath: path) else {
            throw MkvSubtitleIndexError("file not found: \(path)")
        }
        guard let handle = FileHandle(forReadingAtPath: path) else {
            throw MkvSubtitleIndexError("cannot open file: \(path)")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        self.length = (attrs[.size] as? NSNumber)?.intValue ?? 0
        self.handle = handle
    }

    public func read(at offset: Int, count: Int) async throws -> Data {
        guard offset >= 0, count > 0, offset < length else { return Data() }
        return lock.withLock {
            guard !closed else { return Data() }
            do {
                try handle.seek(toOffset: UInt64(offset))
                return try handle.read(upToCount: count) ?? Data()
            } catch {
                return Data()
            }
        }
    }

    public func close() async {
        lock.withLock {
            guard !closed else { return }
            closed = true
            try? handle.close()
        }
    }
}

/// In-memory `RandomAccessReader` for unit tests.
public final class DataRandomAccessReader: RandomAccessReader, Sendable {
    private let data: Data
    public var length: Int { data.count }

    public init(data: Data) {
        self.data = data
    }

    public func read(at offset: Int, count: Int) async throws -> Data {
        guard offset >= 0, count > 0, offset < data.count else { return Data() }
        let end = min(data.count, offset + count)
        let startIdx = data.index(data.startIndex, offsetBy: offset)
        let endIdx = data.index(data.startIndex, offsetBy: end)
        return data[startIdx..<endIdx]
    }

    public func close() async {}
}

public struct MkvSubtitleIndexError: Error, Sendable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Pure-Swift EBML/Matroska subtitle track enumerator and fallback Cluster cue sampler
/// (port of `lib/playback/subtitle_index/mkv_subtitle_index.dart`).
public final class MkvSubtitleIndex: Sendable {
    private enum EBML {
        static let ebmlHeader = 0x1A45DFA3
        static let segment = 0x18538067
        static let tracks = 0x1654AE6B
        static let trackEntry = 0xAE
        static let trackNumber = 0xD7
        static let trackType = 0x83
        static let flagDefault = 0x88
        static let flagForced = 0x55AA
        static let name = 0x536E
        static let language = 0x22B59C
        static let languageIetf = 0x22B59D
        static let codecId = 0x86
        static let cluster = 0x1F43B675
        static let timecode = 0xE7
        static let simpleBlock = 0xA3
        static let blockGroup = 0xA0
        static let block = 0xA1
        static let trackTypeSubtitle = 17
    }

    public let path: String?
    public let tracks: [IndexedSubtitleTrack]
    private let readerFactory: (@Sendable () throws -> any RandomAccessReader)?

    private init(
        path: String?,
        tracks: [IndexedSubtitleTrack],
        readerFactory: (@Sendable () throws -> any RandomAccessReader)?
    ) {
        self.path = path
        self.tracks = tracks
        self.readerFactory = readerFactory
    }

    /// Opens a local MKV file and enumerates all text subtitle tracks.
    public static func open(path: String) async throws -> MkvSubtitleIndex {
        let reader = try FileRandomAccessReader(path: path)
        let tracks = try await parseTracksFromReader(reader)
        return MkvSubtitleIndex(path: path, tracks: tracks, readerFactory: { try FileRandomAccessReader(path: path) })
    }

    /// Opens an abstract `RandomAccessReader` and enumerates all text subtitle tracks.
    public static func open(reader: any RandomAccessReader) async throws -> MkvSubtitleIndex {
        let tracks = try await parseTracksFromReader(reader)
        return MkvSubtitleIndex(path: nil, tracks: tracks, readerFactory: { reader })
    }

    /// Opens an in-memory MKV blob (convenient for testing).
    public static func open(data: Data) async throws -> MkvSubtitleIndex {
        let reader = DataRandomAccessReader(data: data)
        let tracks = try await parseTracksFromReader(reader)
        return MkvSubtitleIndex(path: nil, tracks: tracks, readerFactory: { DataRandomAccessReader(data: data) })
    }

    /// Samples text subtitle cues from Cluster `SimpleBlock` / `BlockGroup` elements.
    /// Pass `maxCues > 0` to stop early after collecting enough samples.
    public func sampleCues(track: IndexedSubtitleTrack, maxCues: Int = 0) async throws -> IndexedSubtitleCues {
        guard let readerFactory else {
            throw MkvSubtitleIndexError("no reader available for sampling")
        }
        let rawReader = try readerFactory()
        let reader = BufferedEBMLReader(reader: rawReader)
        let closeWhenDone = path != nil
        defer {
            if closeWhenDone {
                Task { await rawReader.close() }
            }
        }

        let firstId = try await reader.readId()
        guard firstId == EBML.ebmlHeader else {
            throw MkvSubtitleIndexError("not a matroska file")
        }
        let headerSize = try await reader.readSize()
        reader.skip(headerSize)

        var cues: [SubtitleCue] = []
        while !reader.isEOF {
            let el = try await reader.readId()
            if el < 0 { break }
            let size = try await reader.readSize()
            if el == EBML.cluster {
                try await Self.collectCluster(reader: reader, clusterSize: size, track: track, cues: &cues, maxCues: maxCues)
                if maxCues > 0 && cues.count >= maxCues { break }
                continue
            }
            if el == EBML.segment {
                continue
            }
            reader.skip(size)
        }
        return IndexedSubtitleCues.sampled(track: track, parsed: cues)
    }

    // MARK: - Track Parsing

    private static func parseTracksFromReader(_ rawReader: any RandomAccessReader) async throws -> [IndexedSubtitleTrack] {
        let reader = BufferedEBMLReader(reader: rawReader)
        let firstId = try await reader.readId()
        guard firstId == EBML.ebmlHeader else {
            throw MkvSubtitleIndexError("not a matroska file")
        }
        let headerSize = try await reader.readSize()
        reader.skip(headerSize)

        var tracks: [IndexedSubtitleTrack] = []
        var segmentCount = 0
        while !reader.isEOF {
            let el = try await reader.readId()
            if el < 0 { break }
            let size = try await reader.readSize()
            if el == EBML.segment {
                segmentCount += 1
                if segmentCount > 1 { break }
                try await walkSegment(reader: reader, segmentSize: size, tracks: &tracks)
                break
            }
            reader.skip(size)
        }
        return tracks
    }

    private static func walkSegment(
        reader: BufferedEBMLReader,
        segmentSize: Int,
        tracks: inout [IndexedSubtitleTrack]
    ) async throws {
        let end = segmentSize < 0 ? -1 : reader.position + segmentSize
        var tracksSeen = false
        while !reader.isEOF && (end < 0 || reader.position < end) {
            let el = try await reader.readId()
            if el < 0 { break }
            let size = try await reader.readSize()
            if el == EBML.tracks {
                tracks.append(contentsOf: try await parseTracks(reader: reader, tracksSize: size))
                tracksSeen = true
                continue
            }
            if el == EBML.cluster && tracksSeen {
                break
            }
            reader.skip(size)
        }
    }

    private struct TrackDraft {
        var trackNumber = 0
        var trackType = 0
        var isDefault = false
        var isForced = false
        var codecId: String?
        var language: String?
        var languageIetf: String?
        var name: String?
    }

    private static func parseTracks(
        reader: BufferedEBMLReader,
        tracksSize: Int
    ) async throws -> [IndexedSubtitleTrack] {
        let end = reader.position + max(0, tracksSize)
        var drafts: [TrackDraft] = []
        while reader.position < end {
            let el = try await reader.readId()
            if el < 0 { break }
            let size = try await reader.readSize()
            if el == EBML.trackEntry {
                if let draft = try await parseTrackEntry(reader: reader, entrySize: size) {
                    drafts.append(draft)
                }
                continue
            }
            reader.skip(size)
        }

        var result: [IndexedSubtitleTrack] = []
        var ordinal = 0
        for d in drafts {
            guard d.trackType == EBML.trackTypeSubtitle, let codec = d.codecId else { continue }
            let isText = codec == IndexedSubtitleTrack.utf8Codec
                || codec == IndexedSubtitleTrack.assCodec
                || codec == IndexedSubtitleTrack.ssaCodec
                || codec == IndexedSubtitleTrack.vttCodec
            guard isText else { continue }
            result.append(IndexedSubtitleTrack(
                trackNumber: d.trackNumber,
                subtitleOrdinal: ordinal,
                codecId: codec,
                language: d.language,
                languageIetf: d.languageIetf,
                name: d.name,
                isDefault: d.isDefault,
                isForced: d.isForced
            ))
            ordinal += 1
        }
        return result
    }

    private static func parseTrackEntry(
        reader: BufferedEBMLReader,
        entrySize: Int
    ) async throws -> TrackDraft? {
        let end = reader.position + max(0, entrySize)
        var draft = TrackDraft()
        while reader.position < end {
            let el = try await reader.readId()
            if el < 0 { break }
            let size = try await reader.readSize()
            switch el {
            case EBML.trackNumber:
                draft.trackNumber = try await reader.readUint(size: size)
            case EBML.trackType:
                draft.trackType = try await reader.readUint(size: size)
            case EBML.flagDefault:
                draft.isDefault = (try await reader.readUint(size: size)) == 1
            case EBML.flagForced:
                draft.isForced = (try await reader.readUint(size: size)) == 1
            case EBML.codecId:
                draft.codecId = try await reader.readString(size: size)
            case EBML.name:
                draft.name = try await reader.readString(size: size)
            case EBML.language:
                draft.language = try await reader.readString(size: size)
            case EBML.languageIetf:
                draft.languageIetf = try await reader.readString(size: size)
            default:
                reader.skip(size)
            }
        }
        return draft.trackNumber > 0 ? draft : nil
    }

    // MARK: - Cluster Sampling

    private static func collectCluster(
        reader: BufferedEBMLReader,
        clusterSize: Int,
        track: IndexedSubtitleTrack,
        cues: inout [SubtitleCue],
        maxCues: Int
    ) async throws {
        let end = clusterSize < 0 ? -1 : reader.position + clusterSize
        var clusterBaseMs = 0
        while !reader.isEOF && (end < 0 || reader.position < end) {
            let el = try await reader.readId()
            if el < 0 { break }
            let size = try await reader.readSize()
            if el == EBML.simpleBlock {
                if let cue = try await parseBlock(reader: reader, blockSize: size, track: track, clusterBaseMs: clusterBaseMs, isSimple: true) {
                    cues.append(cue)
                    if maxCues > 0 && cues.count >= maxCues { return }
                }
                continue
            }
            if el == EBML.blockGroup {
                if let cue = try await parseBlockGroup(reader: reader, groupSize: size, track: track, clusterBaseMs: clusterBaseMs) {
                    cues.append(cue)
                    if maxCues > 0 && cues.count >= maxCues { return }
                }
                continue
            }
            if el == EBML.timecode {
                clusterBaseMs = try await reader.readUint(size: size)
                continue
            }
            reader.skip(size)
        }
    }

    private static func parseBlockGroup(
        reader: BufferedEBMLReader,
        groupSize: Int,
        track: IndexedSubtitleTrack,
        clusterBaseMs: Int
    ) async throws -> SubtitleCue? {
        let end = reader.position + max(0, groupSize)
        var cue: SubtitleCue?
        while reader.position < end {
            let el = try await reader.readId()
            if el < 0 { break }
            let size = try await reader.readSize()
            if el == EBML.block {
                cue = try await parseBlock(reader: reader, blockSize: size, track: track, clusterBaseMs: clusterBaseMs, isSimple: false)
                continue
            }
            reader.skip(size)
        }
        return cue
    }

    private static func parseBlock(
        reader: BufferedEBMLReader,
        blockSize: Int,
        track: IndexedSubtitleTrack,
        clusterBaseMs: Int,
        isSimple: Bool
    ) async throws -> SubtitleCue? {
        guard blockSize > 0 else { return nil }
        let blockStart = reader.position
        let trackId = try await reader.readId()
        let remaining = blockSize - (reader.position - blockStart)
        if trackId < 0 || remaining < 0 {
            if remaining > 0 { reader.skip(remaining) }
            return nil
        }
        if trackId != blockTrackId(for: track.trackNumber) || remaining < 3 {
            if remaining > 0 { reader.skip(remaining) }
            return nil
        }
        let body = try await reader.readBytes(count: remaining)
        return blockBodyToCue(body: body, track: track, clusterBaseMs: clusterBaseMs, allowKeyframeFlag: isSimple)
    }

    private static func blockBodyToCue(
        body: Data,
        track: IndexedSubtitleTrack,
        clusterBaseMs: Int,
        allowKeyframeFlag: Bool
    ) -> SubtitleCue? {
        guard body.count >= 3 else { return nil }
        let bytes = [UInt8](body)
        let rawRel = (Int(bytes[0]) << 8) | Int(bytes[1])
        let relMs = rawRel >= 0x8000 ? rawRel - 0x10000 : rawRel
        let flags = bytes[2]
        if !allowKeyframeFlag && (flags & 0x80) != 0 { return nil }
        if (flags & 0x06) != 0 { return nil } // lacing skipped

        let startMs = max(0, clusterBaseMs + relMs)
        let textData = Data(bytes[3...])
        let text = String(decoding: textData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if track.codecId == IndexedSubtitleTrack.assCodec || track.codecId == IndexedSubtitleTrack.ssaCodec {
            let fields = text.components(separatedBy: ",")
            guard fields.count >= 8 else { return nil }
            let dialogue = "Dialogue: 0,\(assTime(startMs)),\(assTime(startMs + 2000)),\(fields.dropFirst().joined(separator: ","))"
            return SubtitleParsers.parseAss(dialogue).first
        }

        return SubtitleCue(startMs: startMs, endMs: startMs + 2500, text: text)
    }

    private static func assTime(_ ms: Int) -> String {
        let h = ms / 3_600_000
        let m = (ms % 3_600_000) / 60_000
        let s = (ms % 60_000) / 1000
        let cs = (ms % 1000) / 10
        return String(format: "%d:%02d:%02d.%02d", h, m, s, cs)
    }

    private static func blockTrackId(for trackNumber: Int) -> Int {
        for n in 1...8 {
            if trackNumber < (1 << (7 * n)) - 1 {
                return (1 << (7 * n)) | trackNumber
            }
        }
        return trackNumber
    }
}

/// Buffered EBML reader with O(1) skips over media payloads.
private final class BufferedEBMLReader {
    private static let bufferSize = 64 * 1024

    private let reader: any RandomAccessReader
    private var buffer = Data()
    private var bufPos = 0
    private var nextOffset = 0

    init(reader: any RandomAccessReader) {
        self.reader = reader
    }

    var available: Int { buffer.count - bufPos }
    var position: Int { nextOffset - available }
    var isEOF: Bool { position >= reader.length }

    private func fill(need: Int) async throws -> Bool {
        if available >= need { return true }
        if need > Self.bufferSize { return false }

        if bufPos > 0 {
            if available > 0 {
                buffer = Data(buffer[bufPos...])
            } else {
                buffer.removeAll(keepingCapacity: true)
            }
            bufPos = 0
        }

        while available < need && nextOffset < reader.length {
            let want = min(Self.bufferSize - buffer.count, reader.length - nextOffset)
            let chunk = try await reader.read(at: nextOffset, count: want)
            if chunk.isEmpty { break }
            buffer.append(chunk)
            nextOffset += chunk.count
        }
        return available >= need
    }

    func readId() async throws -> Int {
        guard try await fill(need: 1) else { return -1 }
        let first = buffer[buffer.startIndex + bufPos]
        var len = 0
        for i in 0..<8 {
            if (first & (0x80 >> i)) != 0 {
                len = i + 1
                break
            }
        }
        guard len > 0, try await fill(need: len) else { return -1 }
        var value = 0
        for i in 0..<len {
            value = (value << 8) | Int(buffer[buffer.startIndex + bufPos + i])
        }
        bufPos += len
        return value
    }

    func readSize() async throws -> Int {
        guard try await fill(need: 1) else { return -2 }
        let first = buffer[buffer.startIndex + bufPos]
        var len = 0
        for i in 0..<8 {
            if (first & (0x80 >> i)) != 0 {
                len = i + 1
                break
            }
        }
        guard len > 0, try await fill(need: len) else { return -2 }
        let mask = UInt8(0xFF >> len)
        var value = Int(first & mask)
        var allOnes = (first & mask) == mask
        for i in 1..<len {
            let b = buffer[buffer.startIndex + bufPos + i]
            if b != 0xFF { allOnes = false }
            value = (value << 8) | Int(b)
        }
        bufPos += len
        return allOnes ? -1 : value
    }

    func readUint(size: Int) async throws -> Int {
        guard size > 0, size <= 8, try await fill(need: size) else { return 0 }
        var value = 0
        for i in 0..<size {
            value = (value << 8) | Int(buffer[buffer.startIndex + bufPos + i])
        }
        bufPos += size
        return value
    }

    func readString(size: Int) async throws -> String {
        let data = try await readBytes(count: size)
        return String(decoding: data, as: UTF8.self)
    }

    func readBytes(count: Int) async throws -> Data {
        guard count > 0, position + count <= reader.length else { return Data() }
        var out = Data()
        out.reserveCapacity(count)
        if available > 0 {
            let take = min(available, count)
            let start = buffer.index(buffer.startIndex, offsetBy: bufPos)
            let end = buffer.index(start, offsetBy: take)
            out.append(buffer[start..<end])
            bufPos += take
        }
        while out.count < count {
            let want = count - out.count
            let chunk = try await reader.read(at: nextOffset, count: want)
            if chunk.isEmpty { break }
            out.append(chunk)
            nextOffset += chunk.count
        }
        return out
    }

    func skip(_ size: Int) {
        guard size > 0 else { return }
        if size <= available {
            bufPos += size
            return
        }
        let target = min(max(0, position + size), reader.length)
        bufPos = 0
        buffer.removeAll(keepingCapacity: true)
        nextOffset = target
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
