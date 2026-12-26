import Foundation

/// One danmaku comment model (port of `lib/danmaku/danmaku_comment.dart`).
///
/// Common dandanplay / Bilibili mode codes:
/// - `1`, `2`, `3`: rolling scroll
/// - `4`: bottom fixed
/// - `5`: top fixed
/// - `6`: reverse scroll
/// - `7`, `8`: advanced / positioned fixed
public struct DanmakuComment: Sendable, Equatable, Hashable {
    /// Appearance offset relative to media start, in milliseconds.
    public let timeMs: Int
    /// Mode code (second field of `p`).
    public let mode: Int
    /// Text colour as 0xRRGGBB (`0` or `0xFFFFFF` = white).
    public let color: Int
    /// Danmaku message text.
    public let text: String

    public init(timeMs: Int, mode: Int, color: Int, text: String) {
        self.timeMs = timeMs
        self.mode = mode
        self.color = color
        self.text = text
    }

    public var timeSeconds: TimeInterval { Double(timeMs) / 1000.0 }

    public var isScroll: Bool { mode == 1 || mode == 2 || mode == 3 || mode == 6 }
    public var isReverse: Bool { mode == 6 }
    public var isBottom: Bool { mode == 4 }
    public var isTop: Bool { mode == 5 }
    public var isFixed: Bool { mode == 7 || mode == 8 }

    /// Non-white text counts as coloured.
    public var isColored: Bool { color != 0 && color != 0xFFFFFF }

    /// Parses a dandanplay API comment (`p = "time,mode,color,..."`).
    public static func fromDandanplay(p: String, text: String) -> DanmakuComment {
        let parts = p.split(separator: ",", omittingEmptySubsequences: false)
        let t = parts.first.flatMap { Double($0) } ?? 0
        let mode = parts.count > 1 ? (Int(parts[1]) ?? 1) : 1
        let color = parts.count > 2 ? (Int(parts[2]) ?? 0) : 0
        return DanmakuComment(
            timeMs: Int((t * 1000.0).rounded()),
            mode: mode,
            color: color,
            text: text
        )
    }
}

extension Array where Element == DanmakuComment {
    /// True when `timeMs` is non-decreasing, letting callers skip an `O(n log n)` sort
    /// on already-ordered input (dandanplay payloads and most XML exports are ordered).
    var isSortedByTimeMs: Bool {
        guard count > 1 else { return true }
        for i in 1..<count where self[i - 1].timeMs > self[i].timeMs {
            return false
        }
        return true
    }
}

/// Episode match returned by dandanplay `/api/v2/match`.
public struct DanmakuMatch: Sendable, Equatable, Hashable {
    public let episodeId: Int
    public let animeTitle: String
    public let episodeTitle: String

    public init(episodeId: Int, animeTitle: String, episodeTitle: String) {
        self.episodeId = episodeId
        self.animeTitle = animeTitle
        self.episodeTitle = episodeTitle
    }

    public var label: String {
        if animeTitle.isEmpty { return episodeTitle }
        if episodeTitle.isEmpty { return animeTitle }
        return "\(animeTitle) · \(episodeTitle)"
    }
}
