import Foundation

/// Grabber status vocabulary (`scrape_queue.status` state machine).
public enum ScrapeStatus: String, Sendable, CaseIterable {
    case pending
    case running
    case done
    case failed
}

/// Per-item scrape result classification.
public enum ScrapeOutcome: String, Sendable, CaseIterable {
    /// TMDB hit, written to the library.
    case matched
    /// TMDB miss (falls back to the filename scraper).
    case unmatched
    /// `FileFallbackScraper` output: an entry built from the filename only.
    case fallback
    /// Network / parse error; the queue bumps `attempts`.
    case failed
}

/// Summary of one `ScrapeTaskRunner.runOnce` pass.
public struct ScrapeRunSummary: Sendable, Equatable {
    public var total: Int
    public var matched: Int
    public var fallback: Int
    public var failed: Int

    public init(total: Int = 0, matched: Int = 0, fallback: Int = 0, failed: Int = 0) {
        self.total = total
        self.matched = matched
        self.fallback = fallback
        self.failed = failed
    }

    public func add(_ outcome: ScrapeOutcome) -> ScrapeRunSummary {
        ScrapeRunSummary(
            total: total + 1,
            matched: matched + (outcome == .matched ? 1 : 0),
            fallback: fallback + (outcome == .fallback ? 1 : 0),
            failed: failed + (outcome == .failed ? 1 : 0)
        )
    }
}

/// Snapshot of one pending scrape job (queue row + parse context).
public struct ScrapeJob: Sendable, Equatable {
    public let sourceId: Int
    public let remoteKey: String
    public let attempts: Int

    public init(sourceId: Int, remoteKey: String, attempts: Int = 0) {
        self.sourceId = sourceId
        self.remoteKey = remoteKey
        self.attempts = attempts
    }
}
