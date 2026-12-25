import Foundation
import LexinemaCore
import LexinemaSources

/// Origin of a media segment.
public enum MediaSegmentOrigin: String, Sendable, Equatable, Hashable {
    case server
    case introDb
    case theIntroDb
}

/// External lookup identifiers (`ProviderIds` + duration for disambiguation).
public struct MediaSegmentLookupIdentity: Sendable, Equatable, Hashable {
    public let imdbId: String?
    public let tmdbId: Int?
    public let tvdbId: Int?
    public let durationMs: Int?

    public init(
        imdbId: String? = nil,
        tmdbId: Int? = nil,
        tvdbId: Int? = nil,
        durationMs: Int? = nil
    ) {
        self.imdbId = imdbId
        self.tmdbId = tmdbId
        self.tvdbId = tvdbId
        self.durationMs = durationMs
    }

    public init(keys: MediaSegmentLookupKeys) {
        self.init(
            imdbId: keys.imdbId,
            tmdbId: keys.tmdbId,
            tvdbId: keys.tvdbId,
            durationMs: keys.durationMs
        )
    }

    public var hasAnyId: Bool {
        (imdbId?.isEmpty == false)
            || ((tmdbId ?? 0) > 0)
            || ((tvdbId ?? 0) > 0)
    }
}

/// One media segment (Intro / Credits / Outro / Recap / Preview / Commercial / ...).
public struct MediaSegment: Sendable, Equatable, Hashable {
    public let type: String
    public let startMs: Int
    public let endMs: Int
    public let origin: MediaSegmentOrigin

    public init(type: String, startMs: Int, endMs: Int, origin: MediaSegmentOrigin) {
        self.type = type
        self.startMs = startMs
        self.endMs = endMs
        self.origin = origin
    }

    public init(serverSegment: ServerMediaSegment) {
        let origin: MediaSegmentOrigin
        switch serverSegment.origin {
        case .server, .local: origin = .server
        case .external: origin = .theIntroDb
        }
        self.init(
            type: serverSegment.type,
            startMs: serverSegment.startMs,
            endMs: serverSegment.endMs,
            origin: origin
        )
    }

    public var durationMs: Int { max(0, endMs - startMs) }

    public var isIntro: Bool {
        let lower = type.lowercased()
        return lower == "intro" || lower == "introduction"
    }

    public var isCredits: Bool {
        let lower = type.lowercased()
        return lower == "credits" || lower == "outro"
    }

    public var isSkippable: Bool { isIntro || isCredits }

    public func contains(positionMs: Int) -> Bool {
        positionMs >= startMs && positionMs < endMs
    }
}

/// Result of a segment lookup (sorted ascending by `startMs`, deduplicated).
public struct SegmentQueryResult: Sendable, Equatable {
    public static let empty = SegmentQueryResult(segments: [], externalLookedUp: false)

    public let segments: [MediaSegment]
    public let externalLookedUp: Bool

    public init(segments: [MediaSegment], externalLookedUp: Bool = false) {
        self.segments = Self.mergeAndSort(segments)
        self.externalLookedUp = externalLookedUp
    }

    /// Returns the active segment at `positionMs`, if any.
    public func active(at positionMs: Int) -> MediaSegment? {
        segments.first { $0.contains(positionMs: positionMs) }
    }

    /// Returns the first segment starting strictly after `positionMs`.
    public func next(after positionMs: Int) -> MediaSegment? {
        segments.first { $0.startMs > positionMs }
    }

    /// Deduplicates exact/overlapping same-type segments and sorts by `startMs`.
    public static func mergeAndSort(_ raw: [MediaSegment]) -> [MediaSegment] {
        guard !raw.isEmpty else { return [] }
        let sorted = raw.filter { $0.endMs > $0.startMs }.sorted {
            if $0.startMs != $1.startMs { return $0.startMs < $1.startMs }
            return $0.endMs < $1.endMs
        }
        var out: [MediaSegment] = []
        for seg in sorted {
            if let last = out.last,
               last.type.lowercased() == seg.type.lowercased(),
               last.origin == seg.origin,
               seg.startMs <= last.endMs {
                let mergedEnd = max(last.endMs, seg.endMs)
                out[out.count - 1] = MediaSegment(type: last.type, startMs: last.startMs, endMs: mergedEnd, origin: last.origin)
            } else {
                out.append(seg)
            }
        }
        return out
    }
}

/// Action recommended by `SegmentSkipStateMachine` for the current playback position.
public enum SegmentSkipAction: Sendable, Equatable {
    case none
    case showButton(segment: MediaSegment)
    case countdown(segment: MediaSegment, remainingSeconds: Int)
    case skipNow(segment: MediaSegment)
}

/// Segment skip decision state machine supporting `never / ask / countdown / detect / auto`.
///
/// Preserves the 1.3.0 UX rule: seeking backwards from the main feature back into an
/// intro segment suppresses automatic skipping/countdown and shows the skip button only.
public struct SegmentSkipStateMachine: Sendable {
    public static let defaultCountdownSeconds = 3

    public var countdownDurationSeconds: Int
    private var lastPositionMs: Int?
    private var suppressedAutoSegments: Set<String> = []
    private var cancelledCountdownSegments: Set<String> = []
    private var countdownStartTime: [String: TimeInterval] = [:]

    public init(countdownDurationSeconds: Int = defaultCountdownSeconds) {
        self.countdownDurationSeconds = max(1, countdownDurationSeconds)
    }

    public mutating func reset() {
        lastPositionMs = nil
        suppressedAutoSegments.removeAll()
        cancelledCountdownSegments.removeAll()
        countdownStartTime.removeAll()
    }

    /// Dismisses the active countdown for `segment` (keeps the manual skip button visible).
    public mutating func cancelCountdown(for segment: MediaSegment) {
        let key = segmentKey(segment)
        cancelledCountdownSegments.insert(key)
        countdownStartTime.removeValue(forKey: key)
    }

    /// Evaluates what skip UI / action should occur for the current position.
    public mutating func evaluate(
        positionMs: Int,
        result: SegmentQueryResult,
        introMode: SegmentSkipMode,
        creditsMode: SegmentSkipMode,
        now: TimeInterval
    ) -> SegmentSkipAction {
        let previousPos = lastPositionMs
        lastPositionMs = positionMs

        // Detect seeking backwards from past a segment's end back inside that segment.
        if let prev = previousPos, prev > positionMs {
            for seg in result.segments where seg.isIntro && prev >= seg.endMs && seg.contains(positionMs: positionMs) {
                let key = segmentKey(seg)
                suppressedAutoSegments.insert(key)
                countdownStartTime.removeValue(forKey: key)
            }
        }

        guard let active = result.active(at: positionMs), active.isSkippable else {
            return .none
        }

        let mode = active.isIntro ? introMode : creditsMode
        let key = segmentKey(active)

        switch mode {
        case .never:
            return .none
        case .ask, .detect:
            return .showButton(segment: active)
        case .auto:
            if suppressedAutoSegments.contains(key) {
                return .showButton(segment: active)
            }
            return .skipNow(segment: active)
        case .countdown:
            if suppressedAutoSegments.contains(key) || cancelledCountdownSegments.contains(key) {
                return .showButton(segment: active)
            }
            let start = countdownStartTime[key] ?? {
                countdownStartTime[key] = now
                return now
            }()
            let elapsed = max(0, now - start)
            let remaining = countdownDurationSeconds - Int(elapsed)
            if remaining <= 0 {
                suppressedAutoSegments.insert(key)
                countdownStartTime.removeValue(forKey: key)
                return .skipNow(segment: active)
            }
            return .countdown(segment: active, remainingSeconds: remaining)
        }
    }

    private func segmentKey(_ segment: MediaSegment) -> String {
        "\(segment.type.lowercased())|\(segment.startMs)|\(segment.endMs)"
    }
}
