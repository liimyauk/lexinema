import Foundation
import LexinemaCore
import LexinemaPlayback

/// Player-level segment skip decision state machine covering all contract
/// `SegmentSkipMode` values (`.never`, `.ask`, `.countdown`, `.detect`, `.auto`).
///
/// Suppression rules:
/// - Dismissing a 3-second countdown marks that segment suppressed for the rest
///   of the current item (still shows the manual skip button).
/// - Executing a skip (manual or automatic) marks the segment suppressed so
///   scrubbing back inside either an `intro` or `outro` never fights the user.
/// - Scrubbing backwards from past a segment's end back inside that segment
///   also suppresses automatic skipping/countdown for that segment.
/// - `reset()` clears all suppression and countdown state when changing episodes.
public struct PlayerSegmentSkipStateMachine: Sendable {
    public static let defaultCountdownSeconds = 3

    public var countdownDurationSeconds: Int
    public private(set) var suppressedSegmentIds: Set<String> = []
    private var lastPositionMs: Int?
    private var countdownStartTime: [String: TimeInterval] = [:]

    public init(countdownDurationSeconds: Int = defaultCountdownSeconds) {
        self.countdownDurationSeconds = max(1, countdownDurationSeconds)
    }

    public mutating func reset() {
        suppressedSegmentIds.removeAll()
        lastPositionMs = nil
        countdownStartTime.removeAll()
    }

    /// Cancels an active countdown and remembers suppression for this segment.
    public mutating func cancelCountdown(for segment: MediaSegment) {
        let key = Self.segmentKey(segment)
        suppressedSegmentIds.insert(key)
        countdownStartTime.removeValue(forKey: key)
    }

    /// Records that the user skipped `segment` (manually or via auto-skip completion)
    /// so seeking back into it later shows only the manual button.
    public mutating func markSkipped(_ segment: MediaSegment) {
        let key = Self.segmentKey(segment)
        suppressedSegmentIds.insert(key)
        countdownStartTime.removeValue(forKey: key)
    }

    /// Returns whether `segment` is suppressed from automatic skipping/countdown.
    public func isSuppressed(_ segment: MediaSegment) -> Bool {
        suppressedSegmentIds.contains(Self.segmentKey(segment))
    }

    /// Evaluates what skip action or prompt should appear at `positionMs`.
    public mutating func evaluate(
        positionMs: Int,
        result: SegmentQueryResult,
        introMode: SegmentSkipMode,
        outroMode: SegmentSkipMode,
        now: TimeInterval
    ) -> SegmentSkipAction {
        let previous = lastPositionMs
        lastPositionMs = positionMs

        // Suppress intro/outro auto-skip when user seeks backwards from past its end.
        if let prev = previous, prev > positionMs {
            for seg in result.segments where seg.isSkippable && prev >= seg.endMs && seg.contains(positionMs: positionMs) {
                let key = Self.segmentKey(seg)
                suppressedSegmentIds.insert(key)
                countdownStartTime.removeValue(forKey: key)
            }
        }

        guard let active = result.active(at: positionMs), active.isSkippable else {
            // Clear stale countdown start times when outside active segments so re-entering
            // an unsuppressed segment starts a fresh 3-second countdown.
            countdownStartTime.removeAll()
            return .none
        }

        let mode = active.isIntro ? introMode : outroMode
        let key = Self.segmentKey(active)

        switch mode {
        case .never:
            return .none
        case .ask, .detect:
            return .showButton(segment: active)
        case .auto:
            if suppressedSegmentIds.contains(key) {
                return .showButton(segment: active)
            }
            suppressedSegmentIds.insert(key)
            return .skipNow(segment: active)
        case .countdown:
            if suppressedSegmentIds.contains(key) {
                return .showButton(segment: active)
            }
            let start = countdownStartTime[key] ?? {
                countdownStartTime[key] = now
                return now
            }()
            let elapsed = max(0, now - start)
            let remaining = countdownDurationSeconds - Int(elapsed)
            if remaining <= 0 {
                suppressedSegmentIds.insert(key)
                countdownStartTime.removeValue(forKey: key)
                return .skipNow(segment: active)
            }
            return .countdown(segment: active, remainingSeconds: remaining)
        }
    }

    public static func segmentKey(_ segment: MediaSegment) -> String {
        "\(segment.type.lowercased())|\(segment.startMs)|\(segment.endMs)"
    }
}
