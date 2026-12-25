import Foundation

/// Parsed single HTTP `Range: bytes=...` request interval (port of `lib/playback/cache/byte_ranges.dart`).
public struct ByteRange: Sendable, Equatable {
    /// Inclusive start byte offset; nil for suffix ranges (`bytes=-N`).
    public let start: Int?
    /// Inclusive end byte offset; nil for open-ended ranges (`bytes=N-`).
    public let end: Int?
    /// Suffix length for `bytes=-N`.
    public let suffixLength: Int?

    public init(start: Int? = nil, end: Int? = nil, suffixLength: Int? = nil) {
        self.start = start
        self.end = end
        self.suffixLength = suffixLength
    }

    public var isSuffix: Bool {
        start == nil && suffixLength != nil
    }

    /// Parses a single `bytes=...` Range header. Multi-range or invalid headers return nil.
    public static func parse(_ header: String?) -> ByteRange? {
        guard let header else { return nil }
        let value = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = String(value.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spec.isEmpty, !spec.contains(","), let dash = spec.firstIndex(of: "-") else {
            return nil
        }
        let left = String(spec[..<dash]).trimmingCharacters(in: .whitespacesAndNewlines)
        let right = String(spec[spec.index(after: dash)...]).trimmingCharacters(in: .whitespacesAndNewlines)

        if left.isEmpty {
            guard let length = Int(right), length > 0 else { return nil }
            return ByteRange(suffixLength: length)
        }
        guard let start = Int(left), start >= 0 else { return nil }
        if right.isEmpty {
            return ByteRange(start: start)
        }
        guard let end = Int(right), end >= start else { return nil }
        return ByteRange(start: start, end: end)
    }

    /// Resolves this range against a known positive `total` byte length.
    /// Returns nil when `total <= 0` or the requested start is past EOF.
    public func resolve(total: Int) -> (start: Int, end: Int)? {
        guard total > 0 else { return nil }
        if isSuffix, let suffixLength {
            let length = min(max(0, suffixLength), total)
            guard length > 0 else { return nil }
            return (start: total - length, end: total - 1)
        }
        let rawStart = start ?? 0
        let s = min(max(0, rawStart), total - 1)
        let rawEnd = end ?? (total - 1)
        let e = min(max(s, rawEnd), total - 1)
        return (start: s, end: e)
    }

    /// Parses a `Content-Range: bytes start-end/total` (or `bytes */total`) header to extract `total`.
    public static func parseContentRangeTotal(_ header: String?) -> Int? {
        guard let header else { return nil }
        guard let slash = header.lastIndex(of: "/") else { return nil }
        let suffix = header[header.index(after: slash)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard suffix != "*", let total = Int(suffix), total >= 0 else { return nil }
        return total
    }

    /// Formats `bytes start-end/total`.
    public static func contentRange(start: Int, end: Int, total: Int) -> String {
        "bytes \(start)-\(end)/\(total)"
    }
}

/// One slice within a fixed-size block.
public struct BlockSlice: Sendable, Equatable {
    public let index: Int
    public let from: Int
    public let to: Int

    public init(index: Int, from: Int, to: Int) {
        self.index = index
        self.from = from
        self.to = to
    }
}

/// Splits an inclusive byte interval `[start, end]` into fixed-size block slices.
public func blocksFor(start: Int, end: Int, blockSize: Int) -> [BlockSlice] {
    guard blockSize > 0, end >= start else { return [] }
    var out: [BlockSlice] = []
    var pos = start
    while pos <= end {
        let index = pos / blockSize
        let blockStart = index * blockSize
        let from = pos - blockStart
        let to = min(end - blockStart, blockSize - 1)
        out.append(BlockSlice(index: index, from: from, to: to))
        pos = blockStart + to + 1
    }
    return out
}
