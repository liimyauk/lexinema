import Foundation

/// Single thumbnail entry inside a Netflix-style little-endian BIF file.
public struct BifEntry: Sendable, Equatable {
    public let timestampMs: Int
    public let offset: Int
    public let jpeg: Data

    public init(timestampMs: Int, offset: Int, jpeg: Data) {
        self.timestampMs = timestampMs
        self.offset = offset
        self.jpeg = jpeg
    }
}

public struct BifFormatError: Error, Sendable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Netflix-style BIF trickplay thumbnail index parser (port of `lib/playback/bif_file.dart`).
/// Parses directly over `data.withUnsafeBytes` and returns zero-copy `Data` slices.
public struct BifFile: Sendable, Equatable {
    public let version: Int
    public let timescale: Int
    public let intervalMs: Int
    public let entries: [BifEntry]

    public init(version: Int, timescale: Int, intervalMs: Int, entries: [BifEntry]) {
        self.version = version
        self.timescale = timescale
        self.intervalMs = intervalMs
        self.entries = entries
    }

    public static func parse(_ data: Data) throws -> BifFile {
        let totalCount = data.count
        guard totalCount >= 64 else {
            throw BifFormatError("BIF file too short (\(totalCount) bytes)")
        }

        let parsed: (version: Int, timescale: Int, interval: Int, tableEnd: Int, index: [(ts: UInt32, off: Int)]) =
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    throw BifFormatError("BIF buffer unavailable")
                }
                guard base[0] == 0x42, base[1] == 0x49, base[2] == 0x46, base[3] == 0xFF else {
                    throw BifFormatError("Invalid BIF magic header")
                }

                let version = Int(readUInt32LE(base, at: 4))
                let timescale = Int(readUInt32LE(base, at: 12))
                let interval = Int(readUInt32LE(base, at: 16))

                var p = 64
                var index: [(ts: UInt32, off: Int)] = []
                while p + 12 <= totalCount {
                    let ts = readUInt32LE(base, at: p)
                    let offU64 = readUInt64LE(base, at: p + 4)
                    p += 12
                    if ts == 0xFFFF_FFFF { break }
                    if offU64 > UInt64(Int.max) { continue }
                    index.append((ts: ts, off: Int(offU64)))
                }
                return (version, timescale, interval, p, index)
            }

        var entries: [BifEntry] = []
        entries.reserveCapacity(parsed.index.count)
        let baseIndex = data.startIndex
        for i in 0..<parsed.index.count {
            let item = parsed.index[i]
            guard item.off >= parsed.tableEnd, item.off < totalCount else { continue }
            let nextOff = (i + 1 < parsed.index.count) ? parsed.index[i + 1].off : totalCount
            let clampedEnd = min(max(item.off + 1, nextOff), totalCount)
            let tsMs = parsed.timescale > 0
                ? Int((UInt64(item.ts) * 1000) / UInt64(parsed.timescale))
                : Int(item.ts)
            let sliceStart = baseIndex.advanced(by: item.off)
            let sliceEnd = baseIndex.advanced(by: clampedEnd)
            let jpeg = data[sliceStart..<sliceEnd]
            entries.append(BifEntry(timestampMs: tsMs, offset: item.off, jpeg: jpeg))
        }

        return BifFile(
            version: parsed.version,
            timescale: parsed.timescale,
            intervalMs: parsed.interval,
            entries: entries
        )
    }

    /// Binary search for the nearest thumbnail with `timestampMs <= positionMs`
    /// (returns the first entry when `positionMs` precedes the first frame).
    public func nearest(at positionMs: Int) -> BifEntry? {
        guard !entries.isEmpty else { return nil }
        var lo = 0
        var hi = entries.count - 1
        var ans = -1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if entries[mid].timestampMs <= positionMs {
                ans = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return ans < 0 ? entries[0] : entries[ans]
    }

    private static func readUInt32LE(_ base: UnsafePointer<UInt8>, at offset: Int) -> UInt32 {
        UInt32(base[offset])
            | (UInt32(base[offset + 1]) << 8)
            | (UInt32(base[offset + 2]) << 16)
            | (UInt32(base[offset + 3]) << 24)
    }

    private static func readUInt64LE(_ base: UnsafePointer<UInt8>, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(base, at: offset))
        let hi = UInt64(readUInt32LE(base, at: offset + 4))
        return lo | (hi << 32)
    }
}
