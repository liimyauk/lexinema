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

/// Monotonic cursor over a `DanmakuSession`'s ascending comment array, so a playback
/// loop can advance in `O(newly due comments)` instead of binary-searching each tick.
public struct DanmakuCursor: Sendable, Equatable {
    public private(set) var index: Int

    public init(index: Int = 0) {
        self.index = max(0, index)
    }

    /// Repositions to the first comment with `timeMs >= timeMs` (call after a seek or session swap).
    public mutating func seek(to timeMs: Int, in session: DanmakuSession) {
        index = session.lowerBoundIndex(timeMs: timeMs)
    }

    /// Advances past every comment with `timeMs < toMs` and returns the index range it consumed.
    public mutating func advance(toMs: Int, in session: DanmakuSession) -> Range<Int> {
        let comments = session.comments
        let start = max(0, min(index, comments.count))
        var end = start
        while end < comments.count && comments[end].timeMs < toMs {
            end += 1
        }
        index = end
        return start..<end
    }
}

/// Pure-data danmaku session and lane allocator (port of `lib/playback/danmaku_session.dart`).
///
/// Applies local Simplified/Traditional conversion, time offset shifting (dropping
/// comments shifted before `0 ms`), and multi-dimensional filtering.
public final class DanmakuSession: Sendable {
    /// Fixed (top/bottom/advanced) danmaku stay on screen for 5 seconds.
    public static let fixedLifetimeMs = 5000
    /// Share of a scrolling comment's lifetime during which its lane stays blocked.
    private static let scrollGuardFraction = 0.55

    public let settings: DanmakuSettings
    public let comments: [DanmakuComment]

    public init(settings: DanmakuSettings, comments: [DanmakuComment]) {
        self.settings = settings
        let prepared = Self.prepare(comments, settings: settings)
        self.comments = prepared.isSortedByTimeMs ? prepared : prepared.sorted { $0.timeMs < $1.timeMs }
    }

    public var count: Int { comments.count }

    /// Computes scrolling danmaku lifetime in milliseconds (`8000 / speed`).
    public static func scrollLifetimeMs(settings: DanmakuSettings) -> Int {
        let speed = settings.speed > 0 ? settings.speed : 1.0
        return Int((8000.0 / speed).rounded())
    }

    /// Index of the first comment whose `timeMs >= timeMs` (`comments.count` when none).
    public func lowerBoundIndex(timeMs: Int) -> Int {
        var lo = 0
        var hi = comments.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if comments[mid].timeMs < timeMs {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    /// Zero-copy slice of comments whose appearance time falls inside `[fromMs, toMs)`.
    /// Binary search on both ends: `O(log n)`, no array copy (`O(1)` memory).
    public func commentsSlice(fromMs: Int, toMs: Int) -> ArraySlice<DanmakuComment> {
        guard !comments.isEmpty, toMs > fromMs else {
            return comments[comments.startIndex..<comments.startIndex]
        }
        let lo = lowerBoundIndex(timeMs: fromMs)
        let hi = lowerBoundIndex(timeMs: toMs)
        guard hi > lo else { return comments[lo..<lo] }
        return comments[lo..<hi]
    }

    /// Returns comments whose appearance time falls inside `[fromMs, toMs)`.
    /// Uses binary search over the ascending-sorted `comments` array (`O(log n + k)`).
    public func commentsIn(fromMs: Int, toMs: Int) -> [DanmakuComment] {
        Array(commentsSlice(fromMs: fromMs, toMs: toMs))
    }

    /// Release timestamp per scroll lane: lane `i` can accept a new comment once
    /// `nowMs >= releases[i]`. Lanes never touched hold `Int.min`.
    public static func scrollLaneReleaseTimes(live: [LiveDanmaku], lifetimeMs: Int) -> [Int] {
        // Occupied while `Double(now - entered) < lifetimeMs * 0.55`, so the first
        // integer release offset is `ceil(guardMs)` — identical to the old comparison.
        let holdMs = Int((Double(lifetimeMs) * scrollGuardFraction).rounded(.up))
        var releases: [Int] = []
        for item in live where item.comment.isScroll && item.lane >= 0 {
            let release = item.enteredAtMs + holdMs
            if item.lane >= releases.count {
                releases.append(contentsOf: repeatElement(Int.min, count: item.lane - releases.count + 1))
            }
            if release > releases[item.lane] { releases[item.lane] = release }
        }
        return releases
    }

    /// Release timestamp per fixed lane on the requested side (top or bottom).
    public static func fixedLaneReleaseTimes(live: [LiveDanmaku], bottom: Bool) -> [Int] {
        var releases: [Int] = []
        for item in live where !item.comment.isScroll && item.comment.isBottom == bottom && item.lane >= 0 {
            let release = item.enteredAtMs + fixedLifetimeMs
            if item.lane >= releases.count {
                releases.append(contentsOf: repeatElement(Int.min, count: item.lane - releases.count + 1))
            }
            if release > releases[item.lane] { releases[item.lane] = release }
        }
        return releases
    }

    /// First lane whose release timestamp is `<= nowMs`, or `releases.count` if all are busy.
    /// `O(lanes)` — the callers that keep release arrays updated never rescan `live`.
    public static func firstFreeLane(releaseTimes: [Int], nowMs: Int) -> Int {
        for (lane, release) in releaseTimes.enumerated() where release <= nowMs {
            return lane
        }
        return releaseTimes.count
    }

    /// Picks a scroll lane where the previous comment has cleared the entry zone (`0.55 * lifetimeMs`).
    public static func pickScrollLane(
        live: [LiveDanmaku],
        nowMs: Int,
        lifetimeMs: Int
    ) -> Int {
        firstFreeLane(releaseTimes: scrollLaneReleaseTimes(live: live, lifetimeMs: lifetimeMs), nowMs: nowMs)
    }

    /// Picks a fixed (top/bottom) lane with a 5-second mutual exclusion window.
    public static func pickFixedLane(
        live: [LiveDanmaku],
        nowMs: Int,
        bottom: Bool
    ) -> Int {
        firstFreeLane(releaseTimes: fixedLaneReleaseTimes(live: live, bottom: bottom), nowMs: nowMs)
    }

    /// Cheap `mode` / colour / negative-time filters → script conversion → block rules.
    /// Block rules still see the converted text, matching the original pipeline semantics.
    private static func prepare(_ comments: [DanmakuComment], settings: DanmakuSettings) -> [DanmakuComment] {
        guard !comments.isEmpty else { return comments }
        let filter = DanmakuFilter(settings: settings)
        let offset = settings.offsetMs
        let needsConversion = settings.conversion
        let hasBlockRules = filter.hasBlockRules

        if offset == 0 && !needsConversion && !hasBlockRules
            && comments.allSatisfy({ filter.passesVisibility($0) }) {
            return comments
        }

        let direction = DanmakuConversion.fromEnabled(needsConversion)
        var out: [DanmakuComment] = []
        out.reserveCapacity(comments.count)
        for comment in comments {
            // 1) Structural filters first: never spend conversion work on hidden comments.
            guard filter.passesVisibility(comment) else { continue }
            let shiftedMs = comment.timeMs + offset
            guard shiftedMs >= 0 else { continue }
            // 2) Convert, then apply block rules to the converted text.
            let text = needsConversion ? ChineseConverter.convert(comment.text, direction) : comment.text
            if hasBlockRules && !filter.passesBlockRules(text) { continue }
            if shiftedMs == comment.timeMs && text == comment.text {
                out.append(comment)
            } else {
                out.append(DanmakuComment(timeMs: shiftedMs, mode: comment.mode, color: comment.color, text: text))
            }
        }
        return out
    }
}
