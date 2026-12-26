import Foundation
import LexinemaCore

/// `scrape_queue` — port of `db/scrape_queue_repository.dart`.
///
/// The original scrapes through a **queue**: a file fingerprint
/// (size/modified/etag) is the enqueue criterion, `status` runs
/// `pending → running → done/failed`, `attempts` caps retries, and the
/// `scrape_queue_status (status, updated_at)` index supports "next batch".
public final class ScrapeQueueRepository: Sendable {
    public let db: LexinemaDatabase

    public static let pending = "pending"
    public static let running = "running"
    public static let done = "done"
    public static let failed = "failed"

    public init(_ db: LexinemaDatabase) {
        self.db = db
    }

    /// Enqueue; an unchanged fingerprint on a finished task is not re-queued.
    public func enqueue(
        sourceId: Int,
        remoteKey: String,
        fileSize: Int? = nil,
        fileModifiedAt: String? = nil,
        fileEtag: String? = nil
    ) {
        db.execute(
            "INSERT INTO scrape_queue (source_id, remote_key, file_size, file_modified_at, file_etag, status, attempts) "
                + "VALUES (?, ?, ?, ?, ?, 'pending', 0) "
                + "ON CONFLICT(source_id, remote_key) DO UPDATE SET "
                + "file_size = excluded.file_size, file_modified_at = excluded.file_modified_at, "
                + "file_etag = excluded.file_etag, "
                + "status = CASE WHEN scrape_queue.file_size IS excluded.file_size "
                + "AND scrape_queue.file_modified_at IS excluded.file_modified_at "
                + "AND scrape_queue.file_etag IS excluded.file_etag "
                + "THEN scrape_queue.status ELSE 'pending' END, "
                + "attempts = CASE WHEN scrape_queue.file_size IS excluded.file_size "
                + "AND scrape_queue.file_modified_at IS excluded.file_modified_at "
                + "AND scrape_queue.file_etag IS excluded.file_etag "
                + "THEN scrape_queue.attempts ELSE 0 END, "
                + "updated_at = CURRENT_TIMESTAMP",
            [
                .int(Int64(sourceId)),
                .text(remoteKey),
                .optionalInt(fileSize),
                .optionalText(fileModifiedAt),
                .optionalText(fileEtag),
            ]
        )
    }

    /// Enqueue multiple items in a single transaction to minimize fsync amplification.
    public func enqueueBatch(_ items: [ScrapeEnqueueItem]) {
        guard !items.isEmpty else { return }
        try? db.transaction {
            for item in items {
                enqueue(
                    sourceId: item.sourceId,
                    remoteKey: item.remoteKey,
                    fileSize: item.fileSize,
                    fileModifiedAt: item.fileModifiedAt,
                    fileEtag: item.fileEtag
                )
            }
        }
    }

    /// Reset `running` tasks left behind by a crash back to `pending`.
    public func resetStaleRunning() {
        db.execute(
            "UPDATE scrape_queue SET status = 'pending', updated_at = CURRENT_TIMESTAMP "
                + "WHERE status = 'running'"
        )
    }

    /// Next batch of pending tasks (only `pending`, so concurrent runners don't
    /// pull `running` ones).
    public func nextBatch(limit: Int = 20) -> [ScrapeTask] {
        db.query(
            "SELECT * FROM scrape_queue WHERE status = 'pending' ORDER BY updated_at ASC LIMIT ?",
            [.int(Int64(limit))]
        ).map { ScrapeTask.fromRow($0, repository: self) }
    }

    public func markStatus(_ sourceId: Int, _ remoteKey: String, _ status: String, error: String? = nil) {
        db.execute(
            "UPDATE scrape_queue SET status = ?, error = ?, updated_at = CURRENT_TIMESTAMP "
                + "WHERE source_id = ? AND remote_key = ?",
            [.text(status), .optionalText(error), .int(Int64(sourceId)), .text(remoteKey)]
        )
    }

    public func markFailed(_ sourceId: Int, _ remoteKey: String, error: String) {
        db.execute(
            "UPDATE scrape_queue SET status = ?, error = ?, attempts = attempts + 1, "
                + "updated_at = CURRENT_TIMESTAMP WHERE source_id = ? AND remote_key = ?",
            [.text(Self.failed), .text(error), .int(Int64(sourceId)), .text(remoteKey)]
        )
    }

    public func remove(_ sourceId: Int, _ remoteKey: String) {
        db.execute(
            "DELETE FROM scrape_queue WHERE source_id = ? AND remote_key = ?",
            [.int(Int64(sourceId)), .text(remoteKey)]
        )
    }

    public func statusCounts() -> [String: Int] {
        var out: [String: Int] = [:]
        for row in db.query("SELECT status, count(*) AS c FROM scrape_queue GROUP BY status") {
            out[row.string("status") ?? ""] = row.int("c") ?? 0
        }
        return out
    }

    public func count() -> Int {
        db.query("SELECT count(*) AS c FROM scrape_queue").first?.int("c") ?? 0
    }

    /// One row by primary key (useful for tests / retry inspection).
    public func task(_ sourceId: Int, _ remoteKey: String) -> ScrapeTask? {
        db.query(
            "SELECT * FROM scrape_queue WHERE source_id = ? AND remote_key = ? LIMIT 1",
            [.int(Int64(sourceId)), .text(remoteKey)]
        ).first.map { ScrapeTask.fromRow($0, repository: self) }
    }

    public static func pendingStatus() -> String { pending }
}

/// One enqueue payload for ``ScrapeQueueRepository/enqueueBatch(_:)``.
public struct ScrapeEnqueueItem: Sendable, Equatable {
    public var sourceId: Int
    public var remoteKey: String
    public var fileSize: Int?
    public var fileModifiedAt: String?
    public var fileEtag: String?

    public init(
        sourceId: Int,
        remoteKey: String,
        fileSize: Int? = nil,
        fileModifiedAt: String? = nil,
        fileEtag: String? = nil
    ) {
        self.sourceId = sourceId
        self.remoteKey = remoteKey
        self.fileSize = fileSize
        self.fileModifiedAt = fileModifiedAt
        self.fileEtag = fileEtag
    }
}

/// One `scrape_queue` row.
public struct ScrapeTask: Sendable, Equatable {
    public var sourceId: Int
    public var remoteKey: String
    public var fileSize: Int?
    public var fileModifiedAt: String?
    public var fileEtag: String?
    public var status: String
    public var attempts: Int
    public var error: String?
    public var updatedAt: String?

    public init(
        sourceId: Int,
        remoteKey: String,
        fileSize: Int? = nil,
        fileModifiedAt: String? = nil,
        fileEtag: String? = nil,
        status: String = ScrapeQueueRepository.pending,
        attempts: Int = 0,
        error: String? = nil,
        updatedAt: String? = nil
    ) {
        self.sourceId = sourceId
        self.remoteKey = remoteKey
        self.fileSize = fileSize
        self.fileModifiedAt = fileModifiedAt
        self.fileEtag = fileEtag
        self.status = status
        self.attempts = attempts
        self.error = error
        self.updatedAt = updatedAt
    }

    public static func fromRow(_ row: SQLiteRow, repository: ScrapeQueueRepository? = nil) -> ScrapeTask {
        ScrapeTask(
            sourceId: row.int("source_id") ?? 0,
            remoteKey: row.string("remote_key") ?? "",
            fileSize: row.int("file_size"),
            fileModifiedAt: row.string("file_modified_at"),
            fileEtag: row.string("file_etag"),
            status: row.string("status") ?? ScrapeQueueRepository.pending,
            attempts: row.int("attempts") ?? 0,
            error: row.string("error"),
            updatedAt: row.string("updated_at")
        )
    }

    /// Snapshot as the original `ScrapeJob` model.
    public var job: ScrapeJob {
        ScrapeJob(sourceId: sourceId, remoteKey: remoteKey, attempts: attempts)
    }
}
