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
        let bytes = [UInt8](data)
        guard bytes.count >= 64 else {
            throw BifFormatError("BIF file too short (\(bytes.count) bytes)")
        }
        guard bytes[0] == 0x42, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0xFF else {
            throw BifFormatError("Invalid BIF magic header")
        }

        let version = Int(readUInt32LE(bytes, at: 4))
        let timescale = Int(readUInt32LE(bytes, at: 12))
        let interval = Int(readUInt32LE(bytes, at: 16))

        var p = 64
        var index: [(ts: UInt32, off: Int)] = []
        while p + 12 <= bytes.count {
            let ts = readUInt32LE(bytes, at: p)
            let offU64 = readUInt64LE(bytes, at: p + 4)
            p += 12
            if ts == 0xFFFF_FFFF { break }
            if offU64 > UInt64(Int.max) { continue }
            index.append((ts: ts, off: Int(offU64)))
        }

        var entries: [BifEntry] = []
        entries.reserveCapacity(index.count)
        for i in 0..<index.count {
            let item = index[i]
            guard item.off >= p, item.off < bytes.count else { continue }
            let nextOff = (i + 1 < index.count) ? index[i + 1].off : bytes.count
            let clampedEnd = min(max(item.off + 1, nextOff), bytes.count)
            let tsMs = timescale > 0
                ? Int((UInt64(item.ts) * 1000) / UInt64(timescale))
                : Int(item.ts)
            let jpeg = Data(bytes[item.off..<clampedEnd])
            entries.append(BifEntry(timestampMs: tsMs, offset: item.off, jpeg: jpeg))
        }

        return BifFile(
            version: version,
            timescale: timescale,
            intervalMs: interval,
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

    private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readUInt64LE(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(bytes, at: offset))
        let hi = UInt64(readUInt32LE(bytes, at: offset + 4))
        return lo | (hi << 32)
    }
}
