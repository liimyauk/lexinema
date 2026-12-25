import Foundation

/// Pure sentence-level subtitle navigation helpers (port of `lib/playback/sentence_navigation.dart`).
public enum SentenceNavigation {
    public static let defaultRevisitThreshold: TimeInterval = 1.2

    /// Returns the index of the last cue with `start <= position`, or `-1` if before the first cue.
    public static func sentenceIndex(at position: TimeInterval, in cues: [SubtitleCue]) -> Int {
        var lo = 0
        var hi = cues.count - 1
        var result = -1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if cues[mid].start <= position {
                result = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return result
    }

    /// Computes the target timestamp for "Previous sentence":
    /// - If past the current cue's end (in a gap) or past `revisitThreshold` inside it, replays current cue.
    /// - Otherwise jumps to the previous cue (clamped to the first cue).
    /// - Returns nil before the first cue or when `cues` is empty.
    public static func previousTarget(
        cues: [SubtitleCue],
        position: TimeInterval,
        revisitThreshold: TimeInterval = defaultRevisitThreshold
    ) -> TimeInterval? {
        guard !cues.isEmpty else { return nil }
        let idx = sentenceIndex(at: position, in: cues)
        guard idx >= 0 else { return nil }
        let current = cues[idx]
        if position >= current.end {
            return current.start
        }
        if position - current.start > revisitThreshold {
            return current.start
        }
        if idx == 0 {
            return current.start
        }
        return cues[idx - 1].start
    }

    /// Computes the target timestamp for repeating the active (or most recent) sentence.
    public static func repeatCurrentTarget(
        cues: [SubtitleCue],
        position: TimeInterval
    ) -> TimeInterval? {
        guard !cues.isEmpty else { return nil }
        let idx = sentenceIndex(at: position, in: cues)
        guard idx >= 0 else { return nil }
        return cues[idx].start
    }

    /// Computes the target timestamp for "Next sentence"; nil when already at/after the last cue.
    public static func nextTarget(
        cues: [SubtitleCue],
        position: TimeInterval
    ) -> TimeInterval? {
        guard !cues.isEmpty else { return nil }
        let idx = sentenceIndex(at: position, in: cues)
        let next = idx + 1
        guard next >= 0, next < cues.count else { return nil }
        return cues[next].start
    }
}
