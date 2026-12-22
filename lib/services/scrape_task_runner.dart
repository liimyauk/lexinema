/// 刮削任务执行器 —— 对应原版 `services/scrape_task_runner.dart`
/// （类名 `ScrapeTaskRunner` / `scrapeTaskRunnerProvider` / `scrapeStartupProvider`
/// 取自 AOT 串池）。
///
/// 日志契约（AOT 串池逐字）：
/// * 运行汇总落 `lexinema.scrape`：`Scrape run finished matched=N failed=M`
///   （`matched=` / ` failed=` 两个片段均在池中）；
/// * 单项失败落 `lexinema.scraper`：`<path> scrape failed attempts=N`
///   （池中 ` scrape failed` 与 ` attempts=` 片段）。
/// 子系统归属（scrape vs scraper）为推断，精确分工 D5。
library;

import 'dart:async';

import 'package:path/path.dart' as p;

import '../db/scrape_queue_repository.dart';
import '../models/scrape_status.dart';
import '../scraper/scraper_pipeline.dart';
import '../services/logging/app_log.dart';

class ScrapeTaskRunner {
  ScrapeTaskRunner({required this.queue, required this.pipeline});

  final ScrapeQueueRepository queue;
  final ScraperPipeline pipeline;
  Future<void> _runLock = Future<void>.value();

  /// 处理一批待刮削任务（串行单飞，防止并发调用重复抓取同一任务）。
  /// 空批次不落日志（避免每次启动都打一行 0/0）。
  Future<ScrapeRunSummary> runOnce({int limit = 20}) {
    final prev = _runLock;
    final done = Completer<void>();
    _runLock = done.future;
    return prev.catchError((_) {}).then((_) async {
      try {
        return await _runOnceLocked(limit: limit);
      } finally {
        done.complete();
      }
    });
  }

  Future<ScrapeRunSummary> _runOnceLocked({int limit = 20}) async {
    final batch = queue.nextBatch(limit: limit);
    var summary = const ScrapeRunSummary();
    for (final task in batch) {
      if (task.status == ScrapeQueueRepository.done) continue;
      queue.markStatus(task.sourceId, task.remoteKey, ScrapeStatus.running);
      try {
        final outcome = await pipeline.process(ScrapeTarget(
          sourceId: task.sourceId,
          remoteKey: task.remoteKey,
          container: p.extension(task.remoteKey).isEmpty
              ? null
              : p.extension(task.remoteKey).replaceFirst('.', ''),
          fileSize: task.fileSize,
          fileModifiedAt: task.fileModifiedAt,
          fileEtag: task.fileEtag,
        ));
        queue.markStatus(
          task.sourceId,
          task.remoteKey,
          outcome == ScrapeOutcome.failed
              ? ScrapeStatus.failed
              : ScrapeStatus.done,
        );
        summary = summary.add(outcome);
      } catch (error) {
        queue.markFailed(task.sourceId, task.remoteKey, error: '$error');
        AppLog.w('lexinema.scraper',
            '${task.remoteKey} scrape failed attempts=${task.attempts + 1}');
        summary = summary.add(ScrapeOutcome.failed);
      }
    }
    if (summary.total > 0) {
      AppLog.i('lexinema.scrape',
          'Scrape run finished matched=${summary.matched} failed=${summary.failed}');
    }
    return summary;
  }
}
