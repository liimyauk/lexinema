import Foundation

/// Active on-screen danmaku layout item consumed by the SwiftUI `Canvas` layer.
public struct LiveDanmaku: Sendable, Equatable {
    public let comment: DanmakuComment
    public let lane: Int
    public let enteredAtMs: Int

    public init(comment: DanmakuComment, lane: Int, enteredAtMs: Int) {
        self.comment = comment
        self.lane = lane
        self.enteredAtMs = enteredAtMs
    }
}

/// Pure-data danmaku session and lane allocator (port of `lib/playback/danmaku_session.dart`).
///
/// Applies local Simplified/Traditional conversion, time offset shifting (dropping
/// comments shifted before `0 ms`), and multi-dimensional filtering.
public final class DanmakuSession: Sendable {
    /// Fixed (top/bottom/advanced) danmaku stay on screen for 5 seconds.
    public static let fixedLifetimeMs = 5000

    public let settings: DanmakuSettings
    public let comments: [DanmakuComment]

    public init(settings: DanmakuSettings, comments: [DanmakuComment]) {
        self.settings = settings
        let prepared = Self.prepare(comments, settings: settings)
        self.comments = DanmakuFilter(settings: settings).apply(prepared).sorted { $0.timeMs < $1.timeMs }
    }

    public var count: Int { comments.count }

    /// Computes scrolling danmaku lifetime in milliseconds (`8000 / speed`).
    public static func scrollLifetimeMs(settings: DanmakuSettings) -> Int {
        let speed = settings.speed > 0 ? settings.speed : 1.0
        return Int((8000.0 / speed).rounded())
    }

    /// Returns comments whose appearance time falls inside `[fromMs, toMs)`.
    /// Uses binary search over the ascending-sorted `comments` array (`O(log n + k)`).
    public func commentsIn(fromMs: Int, toMs: Int) -> [DanmakuComment] {
        guard !comments.isEmpty, toMs > fromMs else { return [] }
        // Binary search for the first index with `timeMs >= fromMs`.
        var lo = 0
        var hi = comments.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if comments[mid].timeMs < fromMs {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        var out: [DanmakuComment] = []
        var idx = lo
        while idx < comments.count && comments[idx].timeMs < toMs {
            out.append(comments[idx])
            idx += 1
        }
        return out
    }

    /// Picks a scroll lane where the previous comment has cleared the entry zone (`0.55 * lifetimeMs`).
    public static func pickScrollLane(
        live: [LiveDanmaku],
        nowMs: Int,
        lifetimeMs: Int
    ) -> Int {
        var maxLane = -1
        for item in live where item.comment.isScroll {
            if item.lane > maxLane { maxLane = item.lane }
        }
        let guardMs = Double(lifetimeMs) * 0.55
        for lane in 0...(maxLane + 1) {
            let occupied = live.contains { item in
                item.comment.isScroll
                    && item.lane == lane
                    && Double(nowMs - item.enteredAtMs) < guardMs
            }
            if !occupied { return lane }
        }
        return maxLane + 1
    }

    /// Picks a fixed (top/bottom) lane with a 5-second mutual exclusion window.
    public static func pickFixedLane(
        live: [LiveDanmaku],
        nowMs: Int,
        bottom: Bool
    ) -> Int {
        var maxLane = -1
        for item in live where !item.comment.isScroll && item.comment.isBottom == bottom {
            if item.lane > maxLane { maxLane = item.lane }
        }
        for lane in 0...(maxLane + 1) {
            let occupied = live.contains { item in
                !item.comment.isScroll
                    && item.comment.isBottom == bottom
                    && item.lane == lane
                    && (nowMs - item.enteredAtMs) < fixedLifetimeMs
            }
            if !occupied { return lane }
        }
        return maxLane + 1
    }

    private static func prepare(_ comments: [DanmakuComment], settings: DanmakuSettings) -> [DanmakuComment] {
        let needsConversion = settings.conversion
        let offset = settings.offsetMs
        if (!needsConversion && offset == 0) || comments.isEmpty {
            return comments
        }
        let direction = DanmakuConversion.fromEnabled(needsConversion)
        var out: [DanmakuComment] = []
        out.reserveCapacity(comments.count)
        for comment in comments {
            let shiftedMs = comment.timeMs + offset
            if shiftedMs < 0 { continue }
            let text = needsConversion ? ChineseConverter.convert(comment.text, direction) : comment.text
            out.append(DanmakuComment(timeMs: shiftedMs, mode: comment.mode, color: comment.color, text: text))
        }
        return out
    }
}
