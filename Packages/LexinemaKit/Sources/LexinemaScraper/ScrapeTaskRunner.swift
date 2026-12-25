import Foundation
import LexinemaCore
import LexinemaDatabase

/// Single-flight scrape queue runner (port of `lib/services/scrape_task_runner.dart`).
///
/// Advances tasks through `pending -> running -> done/failed` and bumps retry attempts on error.
/// Emits contract log lines:
/// - `lexinema.scrape`: `Scrape run finished matched=N failed=M`
/// - `lexinema.scraper`: `<path> scrape failed attempts=N`
public actor ScrapeTaskRunner {
    public let queue: ScrapeQueueRepository
    public let pipeline: ScraperPipeline

    public init(queue: ScrapeQueueRepository, pipeline: ScraperPipeline) {
        self.queue = queue
        self.pipeline = pipeline
    }

    /// Processes a single batch of pending tasks sequentially (actor guarantees single-flight).
    /// Empty batches emit no log line.
    @discardableResult
    public func runOnce(limit: Int = 20) async -> ScrapeRunSummary {
        let batch = queue.nextBatch(limit: limit)
        var summary = ScrapeRunSummary()

        for task in batch {
            if task.status == ScrapeQueueRepository.done { continue }
            queue.markStatus(task.sourceId, task.remoteKey, ScrapeStatus.running.rawValue)

            let ext = URL(fileURLWithPath: task.remoteKey).pathExtension
            let target = ScrapeTarget(
                sourceId: task.sourceId,
                remoteKey: task.remoteKey,
                container: ext.isEmpty ? nil : ext,
                fileSize: task.fileSize,
                fileModifiedAt: task.fileModifiedAt,
                fileEtag: task.fileEtag
            )

            do {
                let outcome = try await pipeline.process(target)
                let nextStatus = outcome == .failed ? ScrapeStatus.failed.rawValue : ScrapeStatus.done.rawValue
                queue.markStatus(task.sourceId, task.remoteKey, nextStatus)
                summary = summary.add(outcome)
            } catch {
                queue.markFailed(task.sourceId, task.remoteKey, error: "\(error)")
                AppLog.w("lexinema.scraper", "\(task.remoteKey) scrape failed attempts=\(task.attempts + 1)")
                summary = summary.add(.failed)
            }
        }

        if summary.total > 0 {
            AppLog.i("lexinema.scrape", "Scrape run finished matched=\(summary.matched) failed=\(summary.failed)")
        }
        return summary
    }
}
