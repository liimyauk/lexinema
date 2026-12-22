import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/external_subtitles_repository.dart';
import 'package:lexinema/db/learning_cache_repository.dart';
import 'package:lexinema/db/media_repository.dart';
import 'package:lexinema/db/remote_favorites_repository.dart';
import 'package:lexinema/db/scrape_queue_repository.dart';
import 'package:lexinema/db/sources_repository.dart';
import 'package:lexinema/db/subtitle_track_languages_repository.dart';
import 'package:lexinema/db/track_selections_repository.dart';

/// 仓储层测试：每条断言对应原版一张表的行为契约。
void main() {
  late Directory dir;
  late LexinemaDatabase db;
  late int sourceId;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lexinema_repo_test');
    db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
    sourceId = SourcesRepository(db).insert(const SourceRow(
      type: 'emby',
      name: '客厅 Emby',
      baseUrl: 'http://srv:8096',
      credentialRef: 'source:srv1',
    ));
  });

  tearDown(() {
    db.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('sources：增改查删 + 外键级联', () {
    final repo = SourcesRepository(db);
    expect(repo.count(), 1);
    final row = repo.byId(sourceId)!;
    expect(row.type, 'emby');
    expect(row.name, '客厅 Emby');
    expect(row.enabled, isTrue);
    expect(row.showInSidebar, isTrue);
    expect(row.createdAt, isNotNull);

    repo.setNeedsReauth(sourceId, true);
    expect(repo.byId(sourceId)!.needsReauth, isTrue);

    repo.update(const SourceRow(
      id: 1,
      type: 'emby',
      name: '客厅 Emby 2',
      baseUrl: 'http://srv:8096',
      sortOrder: 3,
    ));
    expect(repo.byId(sourceId)!.name, '客厅 Emby 2');
    expect(repo.byId(sourceId)!.sortOrder, 3);
    expect(repo.byType('emby'), hasLength(1));
    expect(repo.byType('plex'), isEmpty);

    // 级联：先挂上依赖这个源的行
    LearningCacheRepository(db);
    ScrapeQueueRepository(db).enqueue(sourceId: sourceId, remoteKey: '/a.mkv');
    RemoteFavoritesRepository(db).add(sourceId, '/a.mkv');
    TrackSelectionsRepository(db)
        .saveAudio(sourceId, '/a.mkv', 0);
    ExternalSubtitlesRepository(db).add(
      sourceId: sourceId,
      remoteKey: '/a.mkv',
      path: '/tmp/a.zh.srt',
      origin: ExternalSubtitlesRepository.originSidecar,
      language: 'zh',
      title: '中文',
    );
    repo.delete(sourceId);
    expect(repo.count(), 0);
    expect(ScrapeQueueRepository(db).count(), 0);
    expect(RemoteFavoritesRepository(db).count(), 0);
    expect(TrackSelectionsRepository(db).count(), 0);
    expect(ExternalSubtitlesRepository(db).count(), 0);
  });

  test('file_browser_preferences：默认值 + upsert', () {
    final repo = SourcesRepository(db);
    final defaults = repo.preferences(sourceId);
    expect(defaults.layout, 'grid');
    expect(defaults.sort, 'name');
    expect(defaults.folderView, isFalse);
    expect(defaults.sortDescending, isFalse);

    repo.savePreferences(FileBrowserPreferences(
      sourceId: sourceId,
      folderView: true,
      layout: 'list',
      sort: 'added',
      sortDescending: true,
    ));
    final saved = repo.preferences(sourceId);
    expect(saved.folderView, isTrue);
    expect(saved.layout, 'list');
    expect(saved.sort, 'added');
    expect(saved.sortDescending, isTrue);
    expect(db.select('SELECT * FROM file_browser_preferences'), hasLength(1));
  });

  test('media/user_data：条目、版本唯一键、断点与已看', () {
    final repo = MediaRepository(db);
    final entryId = repo.insertEntry(const EntryRow(
      kind: 'movie',
      tmdbId: '603',
      title: 'The Matrix',
      year: 1999,
    ));
    // tmdb_id 有索引（原版 media_entries_tmdb）
    expect(repo.entryByTmdb('603')!.title, 'The Matrix');
    expect(repo.entryById(entryId)!.year, 1999);

    repo.upsertVersion(VersionRow(
      entryId: entryId,
      sourceId: sourceId,
      remoteKey: '/movies/matrix.mkv',
      container: 'mkv',
      fileSize: 1024,
    ));
    repo.upsertVersion(VersionRow(
      entryId: entryId,
      sourceId: sourceId,
      remoteKey: '/movies/matrix.mkv',
      container: 'mkv',
      fileSize: 2048,
    ));
    // unique(source_id, remote_key) 保证只有一行，且被更新
    expect(db.select('SELECT * FROM media_versions'), hasLength(1));
    expect(repo.versionFor(sourceId, '/movies/matrix.mkv')!.fileSize, 2048);
    repo.setVersionSize(1, width: 1920, height: 1080);
    expect(repo.versionFor(sourceId, '/movies/matrix.mkv')!.width, 1920);

    expect(repo.userData(entryId).positionMs, 0);
    repo.recordPosition(entryId, 540000);
    expect(repo.userData(entryId).positionMs, 540000);
    expect(repo.userData(entryId).played, isFalse);
    repo.setFavorite(entryId, true);
    expect(repo.userData(entryId).favorite, isTrue);
    repo.recordPlayed(entryId);
    final data = repo.userData(entryId);
    expect(data.positionMs, 0);
    expect(data.played, isTrue);
    expect(data.playCount, 1);
    expect(data.favorite, isTrue);
    expect(repo.playedEntries(), hasLength(1));

    repo.updateEntryMetadata(entryId, posterRef: 'lexinemaImageCache/x.jpg');
    expect(repo.entryById(entryId)!.posterRef, 'lexinemaImageCache/x.jpg');

    expect(repo.insertEntry(const EntryRow(
      kind: 'episode',
      title: 'S01E01',
      parentEntryId: 1,
      indexNumber: 1,
    )), isNot(entryId));
    expect(repo.children(1), hasLength(1));
    expect(repo.entryCount(), 2);
    expect(repo.recentlyAdded(), hasLength(2));
  });

  test('learning_cache：翻译 LRU 淘汰 + 词典条目', () {
    final repo = LearningCacheRepository(db);
    expect(repo.translation('t:hello'), isNull);
    repo.putTranslation(cacheKey: 't:hello', translation: '你好', nowMs: 100);
    expect(repo.translation('t:hello'), '你好');
    expect(repo.translationBytes(), utf8.encode('你好').length);
    repo.touchTranslation('t:hello', 500);

    repo.putTranslation(cacheKey: 't:world', translation: '世界', nowMs: 200);
    // 预算只够一条：最久未访问的 t:world（100 < 200）先被淘汰
    final removed =
        repo.evictTranslations(maxBytes: utf8.encode('你好').length);
    expect(removed, 1);
    expect(repo.translation('t:world'), isNull);
    expect(repo.translation('t:hello'), '你好');

    expect(repo.dictionaryEntry('d:hello'), isNull);
    repo.putDictionaryEntry(
        cacheKey: 'd:hello', entryJson: '{"ipa":"həˈloʊ"}', fetchedAtMs: 7);
    expect(repo.dictionaryEntry('d:hello'), '{"ipa":"həˈloʊ"}');
    expect(repo.dictionaryFetchedAt('d:hello'), 7);
    expect(repo.dictionaryCount(), 1);
  });

  test('remote_favorites：镜像服务端状态', () {
    final repo = RemoteFavoritesRepository(db);
    repo.add(sourceId, '/a.mkv');
    repo.add(sourceId, '/a.mkv'); // 幂等
    expect(repo.contains(sourceId, '/a.mkv'), isTrue);
    expect(repo.count(), 1);

    final result = repo.reconcile(sourceId, ['/a.mkv', '/b.mkv']);
    expect(result.added, ['/b.mkv']);
    expect(result.removed, isEmpty);
    final second = repo.reconcile(sourceId, ['/b.mkv']);
    expect(second.removed, ['/a.mkv']);
    expect(repo.keys(sourceId), ['/b.mkv']);

    repo.remove(sourceId, '/b.mkv');
    expect(repo.count(), 0);
  });

  test('scrape_queue：入队去重、状态机、失败重试计数', () {
    final repo = ScrapeQueueRepository(db);
    repo.enqueue(
        sourceId: sourceId,
        remoteKey: '/a.mkv',
        fileSize: 100,
        fileEtag: 'W/"1"');
    expect(repo.count(), 1);
    expect(repo.statusCounts(), {ScrapeQueueRepository.pending: 1});
    expect(repo.nextBatch().single.remoteKey, '/a.mkv');

    // 同一指纹重复入队不应把已完成的任务打回 pending
    repo.markStatus(sourceId, '/a.mkv', ScrapeQueueRepository.done);
    repo.enqueue(
        sourceId: sourceId,
        remoteKey: '/a.mkv',
        fileSize: 100,
        fileEtag: 'W/"1"');
    expect(repo.statusCounts(), {ScrapeQueueRepository.done: 1});

    // 指纹变化 → 重新入队
    repo.enqueue(
        sourceId: sourceId,
        remoteKey: '/a.mkv',
        fileSize: 200,
        fileEtag: 'W/"2"');
    expect(repo.statusCounts(), {ScrapeQueueRepository.pending: 1});

    repo.markFailed(sourceId, '/a.mkv', error: 'boom');
    expect(repo.nextBatch(), isEmpty); // failed 不在待处理集合里
    final task = db.select('SELECT * FROM scrape_queue').first;
    expect(task['attempts'], 1);
    expect(task['error'], 'boom');

    repo.remove(sourceId, '/a.mkv');
    expect(repo.count(), 0);
  });

  test('track_selections：音轨与字幕记忆互不覆盖', () {
    final repo = TrackSelectionsRepository(db);
    repo.saveAudio(sourceId, '/a.mkv', 2);
    var selection = repo.get(sourceId, '/a.mkv');
    expect(selection.audioOrdinal, 2);
    expect(selection.subtitleRemembered, isFalse);

    repo.saveSubtitle(sourceId, '/a.mkv', path: '/subs/a.zh.srt');
    selection = repo.get(sourceId, '/a.mkv');
    expect(selection.audioOrdinal, 2); // 仍在
    expect(selection.subtitleRemembered, isTrue);
    expect(selection.subtitlePath, '/subs/a.zh.srt');

    repo.saveSubtitle(sourceId, '/a.mkv', ordinal: 1);
    selection = repo.get(sourceId, '/a.mkv');
    expect(selection.subtitleOrdinal, 1);
    expect(selection.subtitlePath, isNull);
    expect(repo.count(), 1);
  });

  test('subtitle_track_languages：检测结果落库复用', () {
    final repo = SubtitleTrackLanguagesRepository(db);
    expect(repo.languages(sourceId, '/a.mkv', 'sub:0'), isNull);
    repo.save(sourceId, '/a.mkv', 'sub:0', ['zh', 'en']);
    expect(repo.languages(sourceId, '/a.mkv', 'sub:0'), ['zh', 'en']);
    repo.save(sourceId, '/a.mkv', 'sub:0', ['zh']);
    expect(repo.languages(sourceId, '/a.mkv', 'sub:0'), ['zh']);
    expect(repo.count(), 1);
  });

  test('external_subtitles：按来源登记与去重', () {
    final repo = ExternalSubtitlesRepository(db);
    final id = repo.add(
      sourceId: sourceId,
      remoteKey: '/a.mkv',
      path: '/tmp/a.zh.srt',
      origin: ExternalSubtitlesRepository.originOpenSubtitles,
      language: 'zh',
      title: '中文（OpenSubtitles）',
    );
    expect(id, greaterThan(0));
    expect(repo.forMedia(sourceId, '/a.mkv'), hasLength(1));
    expect(repo.existsPath(sourceId, '/a.mkv', '/tmp/a.zh.srt'), isTrue);
    expect(repo.existsPath(sourceId, '/a.mkv', '/tmp/b.srt'), isFalse);
    repo.remove(id);
    expect(repo.count(), 0);
  });
}
