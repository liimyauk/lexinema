import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/media_repository.dart';
import 'package:lexinema/db/scrape_queue_repository.dart';
import 'package:lexinema/db/sources_repository.dart';
import 'package:lexinema/scraper/media_name_parser.dart';
import 'package:lexinema/scraper/poster_store.dart';
import 'package:lexinema/scraper/scraper_pipeline.dart';
import 'package:lexinema/scraper/tmdb_gateway.dart';
import 'package:lexinema/services/logging/app_log.dart';
import 'package:lexinema/services/scrape_task_runner.dart';

/// ScrapeTaskRunner：队列状态机（pending → running → done/failed + attempts）、
/// 契约日志行（`Scrape run finished matched=N failed=M`（lexinema.scrape）与
/// `<path> scrape failed attempts=N`（lexinema.scraper））、指纹去重不重刮。
void main() {
  late Directory dir;
  late LexinemaDatabase db;
  late ScrapeQueueRepository queue;
  late MediaRepository media;
  late int sourceId;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_runner_test');
    AppLog.start(dir, clock: () => DateTime(2026, 10, 18, 12, 0, 0));
    db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
    queue = ScrapeQueueRepository(db);
    media = MediaRepository(db);
    sourceId = SourcesRepository(db).insert(
        const SourceRow(type: 'local', name: '本地', localPath: '/media'));
  });

  tearDown(() {
    db.close();
    AppLog.instance?.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  String logText() {
    final file = File('${dir.path}/logs/lexinema-2026-10-18.log');
    return file.existsSync() ? file.readAsStringSync() : '';
  }

  ScraperPipeline pipelineOf(MediaScraper scraper) => ScraperPipeline(
        media: media,
        posters: PosterStore(dir,
            client: MockClient(
                (request) async => http.Response.bytes([1], 200))),
        scraper: scraper,
      );

  test('全 matched：状态 done + 汇总日志行逐字', () async {
    queue.enqueue(sourceId: sourceId, remoteKey: '/media/Inception.2010.mkv');
    final runner = ScrapeTaskRunner(
        queue: queue, pipeline: pipelineOf(_AlwaysMatch()));
    final summary = await runner.runOnce();

    expect(summary.total, 1);
    expect(summary.matched, 1);
    expect(queue.statusCounts(), {ScrapeQueueRepository.done: 1});
    final line = logText().trim().split('\n').last;
    expect(line, contains('[lexinema.scrape]'));
    expect(line, contains('Scrape run finished matched=1 failed=0'));
  });

  test('失败：attempts 递增 + 契约失败行 + 状态 failed', () async {
    queue.enqueue(sourceId: sourceId, remoteKey: '/media/Bad.File.mkv');
    var calls = 0;
    final runner = ScrapeTaskRunner(
        queue: queue,
        pipeline: pipelineOf(_CallbackScraper((name) async {
          calls++;
          throw const TmdbException('TMDB request failed (503).');
        })));
    final summary = await runner.runOnce();

    expect(summary.failed, 1);
    expect(calls, 1);
    expect(queue.statusCounts(), {ScrapeQueueRepository.failed: 1});
    expect(logText(), contains('lexinema.scraper'));
    expect(logText(), contains('/media/Bad.File.mkv scrape failed attempts=1'));
  });

  test('空批次不落日志（无 0/0 噪声行）', () async {
    final runner = ScrapeTaskRunner(
        queue: queue, pipeline: pipelineOf(_AlwaysMatch()));
    await runner.runOnce();
    expect(logText().trim(), isEmpty);
  });

  test('指纹未变且已 done：重入队不重刮', () async {
    queue.enqueue(
        sourceId: sourceId,
        remoteKey: '/media/Inception.2010.mkv',
        fileSize: 10);
    var calls = 0;
    final scraper = _CallbackScraper((name) async {
      calls++;
      return const TmdbDetail(tmdbId: '1', title: 'T');
    });
    final runner =
        ScrapeTaskRunner(queue: queue, pipeline: pipelineOf(scraper));
    await runner.runOnce();
    expect(calls, 1);

    // 同指纹再次入队 → 仍是 done，不进批次。
    queue.enqueue(
        sourceId: sourceId,
        remoteKey: '/media/Inception.2010.mkv',
        fileSize: 10);
    final summary = await runner.runOnce();
    expect(summary.total, 0);
    expect(calls, 1);

    // 文件变了（size 不同）→ 重新 pending，重刮。
    queue.enqueue(
        sourceId: sourceId,
        remoteKey: '/media/Inception.2010.mkv',
        fileSize: 99);
    final summary2 = await runner.runOnce();
    expect(summary2.total, 1);
    expect(calls, 2);
  });

  test('fallback（无 key / 未命中）：状态 done，matched=0', () async {
    queue.enqueue(sourceId: sourceId, remoteKey: '/media/老友记/S02E05.mkv');
    final runner = ScrapeTaskRunner(
        queue: queue, pipeline: pipelineOf(_CallbackScraper((n) async => null)));
    final summary = await runner.runOnce();

    expect(summary.matched, 0);
    expect(queue.statusCounts(), {ScrapeQueueRepository.done: 1});
    expect(logText(), contains('Scrape run finished matched=0 failed=0'));
    // 兜底条目真实落库。
    expect(media.entryCount(), 1);
  });
}

class _AlwaysMatch implements MediaScraper {
  @override
  Future<TmdbDetail?> scrapeMovie(ParsedMediaName name) async =>
      const TmdbDetail(tmdbId: '27205', title: 'X');

  @override
  Future<ScrapedEpisode?> scrapeEpisode(ParsedMediaName name) async => null;
}

class _CallbackScraper implements MediaScraper {
  _CallbackScraper(this._movie);
  final Future<TmdbDetail?> Function(ParsedMediaName) _movie;

  @override
  Future<TmdbDetail?> scrapeMovie(ParsedMediaName name) => _movie(name);

  @override
  Future<ScrapedEpisode?> scrapeEpisode(ParsedMediaName name) async => null;
}
