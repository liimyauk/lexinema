import 'database.dart';

/// `scrape_queue` 表 —— 对应原版 `db/scrape_queue_repository.dart`。
///
/// 原版把刮削做成**队列**：文件指纹（size/modified/etag）作为入队判据，
/// `status` 走 `pending → running → done/failed`，`attempts` 做重试上限，
/// 索引 `scrape_queue_status (status, updated_at)` 支撑「取下一批待处理」。
class ScrapeQueueRepository {
  ScrapeQueueRepository(this.db);

  final LexinemaDatabase db;

  static const String pending = 'pending';
  static const String running = 'running';
  static const String done = 'done';
  static const String failed = 'failed';

  /// 入队；指纹未变化且已完成的任务不重复入队（原版行为）。
  void enqueue({
    required int sourceId,
    required String remoteKey,
    int? fileSize,
    String? fileModifiedAt,
    String? fileEtag,
  }) =>
      db.execute(
        'INSERT INTO scrape_queue (source_id, remote_key, file_size, file_modified_at, file_etag, status, attempts) '
        "VALUES (?, ?, ?, ?, ?, 'pending', 0) "
        'ON CONFLICT(source_id, remote_key) DO UPDATE SET '
        'file_size = excluded.file_size, file_modified_at = excluded.file_modified_at, '
        'file_etag = excluded.file_etag, '
        "status = CASE WHEN scrape_queue.file_size IS excluded.file_size "
        "AND scrape_queue.file_modified_at IS excluded.file_modified_at "
        "AND scrape_queue.file_etag IS excluded.file_etag "
        "THEN scrape_queue.status ELSE 'pending' END, "
        "attempts = CASE WHEN scrape_queue.file_size IS excluded.file_size "
        "AND scrape_queue.file_modified_at IS excluded.file_modified_at "
        "AND scrape_queue.file_etag IS excluded.file_etag "
        'THEN scrape_queue.attempts ELSE 0 END, '
        'updated_at = CURRENT_TIMESTAMP',
        [sourceId, remoteKey, fileSize, fileModifiedAt, fileEtag],
      );

  /// 重置上次崩溃残留的 `running` 任务为 `pending`（启动时调用一次）。
  void resetStaleRunning() => db.execute(
        "UPDATE scrape_queue SET status = 'pending', updated_at = CURRENT_TIMESTAMP "
        "WHERE status = 'running'",
      );

  /// 取下一批待处理任务（仅 `pending`，避免并发执行时重复拉取 `running`）。
  List<ScrapeTask> nextBatch({int limit = 20}) => db
      .select(
          "SELECT * FROM scrape_queue WHERE status = 'pending' "
          'ORDER BY updated_at ASC LIMIT ?',
          [limit])
      .map(ScrapeTask.fromRow)
      .toList();

  void markStatus(int sourceId, String remoteKey, String status, {String? error}) =>
      db.execute(
        'UPDATE scrape_queue SET status = ?, error = ?, updated_at = CURRENT_TIMESTAMP '
        'WHERE source_id = ? AND remote_key = ?',
        [status, error, sourceId, remoteKey],
      );

  void markFailed(int sourceId, String remoteKey, {required String error}) =>
      db.execute(
        'UPDATE scrape_queue SET status = ?, error = ?, attempts = attempts + 1, '
        'updated_at = CURRENT_TIMESTAMP WHERE source_id = ? AND remote_key = ?',
        [failed, error, sourceId, remoteKey],
      );

  void remove(int sourceId, String remoteKey) => db.execute(
      'DELETE FROM scrape_queue WHERE source_id = ? AND remote_key = ?',
      [sourceId, remoteKey]);

  Map<String, int> statusCounts() => db
      .select('SELECT status, count(*) AS c FROM scrape_queue GROUP BY status')
      .fold<Map<String, int>>({}, (acc, row) {
    acc[row['status'] as String] = row['c'] as int;
    return acc;
  });

  int count() =>
      db.select('SELECT count(*) AS c FROM scrape_queue').first['c'] as int;
}

/// `scrape_queue` 一行。
class ScrapeTask {
  const ScrapeTask({
    required this.sourceId,
    required this.remoteKey,
    this.fileSize,
    this.fileModifiedAt,
    this.fileEtag,
    this.status = ScrapeQueueRepository.pending,
    this.attempts = 0,
    this.error,
    this.updatedAt,
  });

  final int sourceId;
  final String remoteKey;
  final int? fileSize;
  final String? fileModifiedAt;
  final String? fileEtag;
  final String status;
  final int attempts;
  final String? error;
  final String? updatedAt;

  factory ScrapeTask.fromRow(row) => ScrapeTask(
        sourceId: row['source_id'] as int,
        remoteKey: row['remote_key'] as String,
        fileSize: row['file_size'] as int?,
        fileModifiedAt: row['file_modified_at'] as String?,
        fileEtag: row['file_etag'] as String?,
        status: (row['status'] as String?) ?? ScrapeQueueRepository.pending,
        attempts: (row['attempts'] as int?) ?? 0,
        error: row['error'] as String?,
        updatedAt: row['updated_at'] as String?,
      );
}
