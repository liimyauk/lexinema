/// 刮削状态模型 —— 对应原版 `models/scrape_status.dart`。
///
/// 词表证据（AOT 串池独立词）：`pending` `running` `done` `failed`
/// （`scrape_queue.status` 状态机）与 `matched` `unmatched` `fallback`
/// （`ScrapeOutcome` 结果分类）。`ScrapeJob` / `ScrapeOutcome` /
/// `ScrapeResult` 类名同取自 AOT。
library;

/// `scrape_queue.status` 状态机：pending → running → done | failed。
class ScrapeStatus {
  const ScrapeStatus._();
  static const String pending = 'pending';
  static const String running = 'running';
  static const String done = 'done';
  static const String failed = 'failed';
}

/// 单个条目一次刮削的结果分类。
enum ScrapeOutcome {
  /// TMDB 命中并落库。
  matched,

  /// TMDB 无命中（`unmatched` 后走文件名兜底）。
  unmatched,

  /// `FileFallbackScraper` 产物：按文件名建条目，无元数据。
  fallback,

  /// 出错（网络/解析）；队列记 attempts。
  failed,
}

/// 一次运行（`ScrapeTaskRunner.runOnce`）的汇总。
class ScrapeRunSummary {
  const ScrapeRunSummary({
    this.total = 0,
    this.matched = 0,
    this.fallback = 0,
    this.failed = 0,
  });

  final int total;
  final int matched;
  final int fallback;
  final int failed;

  ScrapeRunSummary add(ScrapeOutcome outcome) => ScrapeRunSummary(
        total: total + 1,
        matched: matched + (outcome == ScrapeOutcome.matched ? 1 : 0),
        fallback: fallback + (outcome == ScrapeOutcome.fallback ? 1 : 0),
        failed: failed + (outcome == ScrapeOutcome.failed ? 1 : 0),
      );
}

/// 一个待刮削任务在运行期的快照（队列行 + 解析现场）。
class ScrapeJob {
  const ScrapeJob({
    required this.sourceId,
    required this.remoteKey,
    this.attempts = 0,
  });

  final int sourceId;
  final String remoteKey;
  final int attempts;
}
