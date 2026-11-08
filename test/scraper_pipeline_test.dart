import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/media_repository.dart';
import 'package:lexinema/db/sources_repository.dart';
import 'package:lexinema/models/scrape_status.dart';
import 'package:lexinema/scraper/poster_store.dart';
import 'package:lexinema/scraper/media_name_parser.dart';
import 'package:lexinema/scraper/scraper_pipeline.dart';
import 'package:lexinema/scraper/tmdb_gateway.dart';

/// 刮削管线：matched/fallback 落库形态、层级（剧→季→集）、tmdb_id 键形
/// （电影 `<id>`、剧集 `tv.<id>`）、海报落盘 `metadata/posters`、
/// `_enrichEntry` 补齐、指纹变化触发重刮。
void main() {
  late Directory dir;
  late LexinemaDatabase db;
  late MediaRepository media;
  late PosterStore posters;
  late int sourceId;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_pipeline_test');
    db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
    media = MediaRepository(db);
    posters = PosterStore(dir, client: MockClient((request) async {
      if (request.url.path.endsWith('/p.jpg')) {
        return http.Response.bytes([1, 2, 3], 200);
      }
      return http.Response('', 404);
    }));
    sourceId = SourcesRepository(db).insert(const SourceRow(
      type: 'local',
      name: '本地',
      localPath: '/media',
    ));
  });

  tearDown(() {
    db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  ScraperPipeline pipelineWith(MediaScraper? scraper) => ScraperPipeline(
        media: media,
        posters: posters,
        scraper: scraper,
      );

  test('电影 matched：entry + version + 海报落盘', () async {
    final pipeline = pipelineWith(_FixedScraper.movie());
    final outcome = await pipeline.process(ScrapeTarget(
        sourceId: sourceId,
        remoteKey: '/media/Inception.2010.mkv',
        container: 'mkv'));

    expect(outcome, ScrapeOutcome.matched);
    final entry = media.entryByTmdb('27205');
    expect(entry, isNotNull);
    expect(entry!.title, '盗梦空间');
    expect(entry.year, 2010);
    expect(entry.posterRef, isNotNull);
    // 海报文件真实落盘在 metadata/posters/ 下。
    expect(entry.posterRef!.startsWith('metadata/posters/'), isTrue);
    expect(File('${dir.path}/${entry.posterRef}').existsSync(), isTrue);

    final version = media.versionFor(sourceId, '/media/Inception.2010.mkv');
    expect(version!.entryId, entry.id);
    expect(version.container, 'mkv');
  });

  test('剧集 matched：剧→季→集三级 + 集标题来自分集详情', () async {
    final pipeline = pipelineWith(_FixedScraper.episode());
    final outcome = await pipeline.process(ScrapeTarget(
        sourceId: sourceId, remoteKey: '/media/Show/S01E02.mkv'));

    expect(outcome, ScrapeOutcome.matched);
    final series = media.entryByTmdb('tv.100');
    expect(series!.kind, 'series');
    expect(series.title, 'Test Show');
    final seasons = media.children(series.id!);
    expect(seasons, hasLength(1));
    expect(seasons.first.kind, 'season');
    expect(seasons.first.indexNumber, 1);
    final episodes = media.children(seasons.first.id!);
    expect(episodes, hasLength(1));
    expect(episodes.first.title, '第二集');
    expect(episodes.first.indexNumber, 2);
    // 集的版本指向 episode 行。
    final version = media.versionFor(sourceId, '/media/Show/S01E02.mkv');
    expect(version!.entryId, episodes.first.id);
  });

  test('同剧第二集：复用剧/季行，不重复建', () async {
    final pipeline = pipelineWith(_FixedScraper.episode());
    await pipeline.process(
        ScrapeTarget(sourceId: sourceId, remoteKey: '/media/Show/S01E01.mkv'));
    await pipeline.process(
        ScrapeTarget(sourceId: sourceId, remoteKey: '/media/Show/S01E02.mkv'));

    final series = media.entryByTmdb('tv.100')!;
    expect(media.children(series.id!), hasLength(1));
    expect(media.entryCount(), 4); // series + season + 2 episodes
  });

  test('fallback：无 scraper 时按文件名建平铺条目', () async {
    final pipeline = pipelineWith(null);
    final outcome = await pipeline.process(
        ScrapeTarget(sourceId: sourceId, remoteKey: '/media/老友记/S02E05.mkv'));

    expect(outcome, ScrapeOutcome.fallback);
    final version = media.versionFor(sourceId, '/media/老友记/S02E05.mkv');
    final entry = media.entryById(version!.entryId)!;
    expect(entry.kind, 'episode');
    expect(entry.title, '老友记 S02E05');
    expect(entry.parentEntryId, isNull);
    expect(entry.tmdbId, isNull);
  });

  test('重复刮同文件：entry/version 不翻倍，缺失字段被补（_enrichEntry）',
      () async {
    final pipeline = pipelineWith(_FixedScraper.movie());
    await pipeline.process(
        ScrapeTarget(sourceId: sourceId, remoteKey: '/media/Inception.2010.mkv'));
    await pipeline.process(
        ScrapeTarget(sourceId: sourceId, remoteKey: '/media/Inception.2010.mkv'));

    expect(media.entryCount(), 1);
    expect(media.libraryRows().length, 1);
    // 二次处理走了 enrich 路径：overview 仍在。
    expect(media.entryByTmdb('27205')!.overview, '梦境中的梦境');
  });

  test('libraryRows：剧集行无自有版本也可入选；watching 定位到集', () async {
    final pipeline = pipelineWith(_FixedScraper.episode());
    await pipeline.process(
        ScrapeTarget(sourceId: sourceId, remoteKey: '/media/Show/S01E01.mkv'));
    final rows = media.libraryRows();
    expect(rows, hasLength(1));
    expect(rows.first.kind, 'series');
    expect(rows.first.versionId, isNull); // 版本挂在集条目上

    // 集的进度 → watching 命中（续播定位到集）。
    final season = media.children(rows.first.entryId).first;
    final episode = media.children(season.id!).first;
    media.recordPosition(episode.id!, 65000);
    final watching = media.libraryRows(watching: true);
    expect(watching, hasLength(1));
    expect(watching.first.kind, 'episode');
    expect(watching.first.positionMs, 65000);
    media.recordPlayed(episode.id!);
    expect(media.libraryRows(watching: true), isEmpty);
  });

  test('episodeVersionsOf：剧集的全部集版本按序', () async {
    final pipeline = pipelineWith(_FixedScraper.episode());
    await pipeline.process(
        ScrapeTarget(sourceId: sourceId, remoteKey: '/media/Show/S01E01.mkv'));
    await pipeline.process(
        ScrapeTarget(sourceId: sourceId, remoteKey: '/media/Show/S01E02.mkv'));
    final series = media.entryByTmdb('tv.100')!;
    final versions = media.episodeVersionsOf(series.id!);
    expect(versions, hasLength(2));
    expect(versions.map((v) => v.remoteKey), [
      '/media/Show/S01E01.mkv',
      '/media/Show/S01E02.mkv',
    ]);
  });

  test('versionsMissingVideoSize / setVersionSize', () async {
    final pipeline = pipelineWith(null);
    await pipeline.process(
        ScrapeTarget(sourceId: sourceId, remoteKey: '/media/Movie.2020.mkv'));
    final missing = media.versionsMissingVideoSize();
    expect(missing, hasLength(1));
    media.setVersionSize(missing.first.id!, width: 1280, height: 720);
    expect(media.versionsMissingVideoSize(), isEmpty);
    final version =
        media.versionFor(sourceId, '/media/Movie.2020.mkv')!;
    expect([version.width, version.height], [1280, 720]);
  });

  test('recordVersionPosition：user_data 续播写入口', () async {
    final pipeline = pipelineWith(_FixedScraper.movie());
    await pipeline.process(
        ScrapeTarget(sourceId: sourceId, remoteKey: '/media/Inception.2010.mkv'));
    final version = media.versionFor(sourceId, '/media/Inception.2010.mkv')!;
    media.recordVersionPosition(version.id!, 42000, finished: false);
    expect(media.userData(version.entryId).positionMs, 42000);
    media.recordVersionPosition(version.id!, 0, finished: true);
    expect(media.userData(version.entryId).played, isTrue);
    expect(media.userData(version.entryId).playCount, 1);
  });
}

/// 固定命中 TMDB 的假 scraper。
class _FixedScraper implements MediaScraper {
  _FixedScraper.movie()
      : _movie = const TmdbDetail(
          tmdbId: '27205',
          title: '盗梦空间',
          year: 2010,
          overview: '梦境中的梦境',
          rating: 8.4,
          posterPath: '/p.jpg',
          runtimeMinutes: 148,
        );

  _FixedScraper.episode() : _movie = null;

  final TmdbDetail? _movie;

  @override
  Future<TmdbDetail?> scrapeMovie(ParsedMediaName name) async => _movie;

  @override
  Future<ScrapedEpisode?> scrapeEpisode(ParsedMediaName name) async =>
      ScrapedEpisode(
        series: const TmdbDetail(
          tmdbId: '100',
          title: 'Test Show',
          isSeries: true,
          posterPath: '/p.jpg',
        ),
        episode: const TmdbEpisodeDetail(name: '第二集', runtimeMinutes: 45),
      );
}
