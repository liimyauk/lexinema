import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/media_repository.dart';
import 'package:lexinema/learning/vocab_store.dart';
import 'package:lexinema/models/queue_item.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/state/app_state.dart';

/// P7 · JSON 文档存储退役（D2 收口）：
/// * 一次性迁移：app.json（sources/history/favorites/tmdbKey）+ vocab.json
///   → 关系表 + defaults `source.*` 键，迁完删除两个文件；
/// * 播放落库三通道：服务器条目（剧集建 series 壳）、打开文件（自动建本地源）；
/// * 收藏 → `user_data.favorite`；生词本 → `dictionary_cache`（word: 前缀）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late AppState app;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lexinema_p7_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    app = AppState(supportDirOverride: dir);
    await app.bootstrap();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  group('一次性迁移（app.json + vocab.json → 表/键，文件删除）', () {
    test('sources/history/favorites/vocab 全部落位', () async {
      final mediaFile = File('${dir.path}/legacy.mp4')
        ..writeAsBytesSync(List.filled(8, 0));
      // 旧形态：app.json 带 sources（含 username/extra）、history、favorites；
      // vocab.json 带两条生词。
      File('${dir.path}/app.json').writeAsStringSync(jsonEncode({
        'sources': [
          {
            'id': 'emby-9',
            'kind': 'emby',
            'name': 'Legacy Emby',
            'address': 'http://10.9.9.9:8096',
            'username': 'legacy-user',
            'password': '',
            'extra': {
              'accessToken': 'tok-1',
              'userId': 'u-1',
              'userName': 'legacy-user',
              'isAdministrator': true,
            },
          },
        ],
        'history': [
          {
            'key': 'emby-9:777',
            'title': '旧播放的电影',
            'localPath': null,
            'url': 'http://x/lexinema_mpv_cache/a',
            'headers': <String, String>{},
            'posterUrl': null,
            'at': '2026-10-01T00:00:00Z',
          },
          {
            'key': 'open:${mediaFile.path}',
            'title': 'legacy.mp4',
            'localPath': mediaFile.path,
            'url': null,
            'headers': <String, String>{},
            'posterUrl': null,
            'at': '2026-10-01T00:00:00Z',
          },
        ],
        'favorites': {
          'emby-9:777': {
            'title': '旧播放的电影',
            'localPath': null,
            'url': null,
            'headers': <String, String>{},
            'posterUrl': null,
          },
        },
      }));
      File('${dir.path}/vocab.json').writeAsStringSync(jsonEncode({
        'entries': [
          {
            'word': 'switch',
            'translation': 'n. 开关',
            'context': 'turn the switch off',
            'mediaTitle': 'Sample',
            'addedAt': '2026-10-02T10:00:00Z',
          },
          {
            'word': 'Abandon',
            'translation': 'v. 放弃',
            'context': '',
            'mediaTitle': 'Sample',
            'addedAt': '2026-10-03T10:00:00Z',
          },
        ],
      }));

      final migrated = AppState(supportDirOverride: dir);
      await migrated.bootstrap();

      // 两个 JSON 文件都删除（原版布局没有它们）。
      expect(File('${dir.path}/app.json').existsSync(), isFalse);
      expect(File('${dir.path}/vocab.json').existsSync(), isFalse);

      // 源：表行 + defaults 键（username/session），extra 完整读回。
      // 两个配置：emby-9（JSON 迁入）+ 旧 open: 历史按父目录自动建的本地源。
      expect(migrated.sourceConfigs, hasLength(2));
      final cfg =
          migrated.sourceConfigs.firstWhere((c) => c.id == 'emby-9');
      expect(cfg.username, 'legacy-user');
      expect(cfg.extra['accessToken'], 'tok-1');
      expect(cfg.extra['userId'], 'u-1');
      expect(migrated.settings.raw('source.credentials.emby-9'),
          'legacy-user');
      expect(
        (migrated.settings.raw('source.session.emby-9') as String)
            .contains('tok-1'),
        isTrue,
      );
      // remote_user_id 列补齐（服务器源）。
      final db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
      try {
        final media = MediaRepository(db);
        final rows = media.libraryRows(topLevelOnly: false, limit: 50);
        // 旧历史两条都建了行；收藏翻过 favorite。
        expect(rows.where((r) => r.title == '旧播放的电影'), isNotEmpty);
        expect(rows.where((r) => r.title == 'legacy.mp4'), isNotEmpty);
        final favTitle = rows
            .where((r) => r.title == '旧播放的电影')
            .map((r) => r.entryId)
            .first;
        expect(media.userData(favTitle).favorite, isTrue);
      } finally {
        db.close();
      }
      expect(migrated.favoriteItems().map((i) => i.title),
          contains('旧播放的电影'));

      // 生词 → dictionary_cache（word: 前缀，按收词时间倒序）。
      final vocab = VocabStore(migrated.learningCache);
      vocab.load();
      expect(vocab.entries.map((e) => e.word).toSet(), {'Abandon', 'switch'});
      expect(vocab.entries.first.word, 'Abandon'); // 较晚收的在前
      expect(vocab.contains('SWITCH'), isTrue);
    });
  });

  group('播放落库三通道', () {
    test('服务器剧集：series 壳幂等 + 集行挂父 + 进度/续播', () async {
      await app.addSource(SourceConfig(
        id: 'e1',
        kind: SourceKind.emby,
        name: 'E1',
        address: 'http://e1:8096',
      ));
      QueueItem episode(int n) => QueueItem(
            key: 'e1:item-$n',
            title: '第$n集',
            target: StreamTarget(url: 'http://127.0.0.1:1/cache/$n'),
            sourceId: 'e1',
            remoteItemId: 'item-$n',
            entryKind: 'Episode',
            seriesId: 'series-42',
            seriesName: 'Test Series',
            episodeNumber: n,
          );
      app.playNow([episode(1)]);
      app.playNow([episode(2)]);

      final db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
      try {
        final media = MediaRepository(db);
        final seriesRows = media.libraryRows(limit: 50)
            .where((r) => r.kind == 'series' && r.title == 'Test Series')
            .toList();
        // 同一部剧只建一个壳（幂等锚点 = series:<id> 版本行）。
        expect(seriesRows, hasLength(1));
        final eps = media
            .libraryRows(topLevelOnly: false, limit: 100)
            .where((r) => r.kind == 'episode')
            .toList();
        expect(eps.map((e) => e.title).toSet(), {'第1集', '第2集'});
        for (final e in eps) {
          expect(e.parentEntryId, seriesRows.first.entryId);
        }
      } finally {
        db.close();
      }

      // 进度 → user_data（服务器键形态 <源id>:<条目id>）。
      app.recordLocalPosition(
          'e1:item-1', const Duration(seconds: 30), finished: false);
      final watching = app.libraryItems(watching: true);
      expect(watching.map((i) => i.title), contains('第1集'));
      expect(watching.firstWhere((i) => i.title == '第1集').startPosition,
          const Duration(seconds: 30));
      // 占位目标：点卡片时 prepareForReplay 重建。
      expect(
          watching.firstWhere((i) => i.title == '第1集').target.url, isNull);
    });

    test('打开文件：自动建本地源 + 行 + 进度 + 收藏', () async {
      final mediaFile = File('${dir.path}/opened/movie.mkv')
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(8, 0));
      app.playNow([
        QueueItem(
          key: 'open:${mediaFile.path}',
          title: 'movie.mkv',
          target: StreamTarget(localPath: mediaFile.path),
        )
      ]);
      // 父目录自动建本地源（与「扫描媒体文件夹」同口径）。
      expect(
        app.sourceConfigs
            .any((s) => s.kind == SourceKind.local && s.address == '${dir.path}/opened'),
        isTrue,
      );
      // 行 + 进度。
      app.recordLocalPosition(
          'open:${mediaFile.path}', const Duration(minutes: 2), finished: false);
      final watching = app.libraryItems(watching: true);
      expect(watching.map((i) => i.title), contains('movie.mkv'));
      // 收藏 → user_data.favorite。
      final item = watching.first;
      expect(app.isFavorite(item.key), isFalse);
      await app.toggleFavorite(item);
      expect(app.isFavorite(item.key), isTrue);
      expect(app.favoriteItems().map((i) => i.title), contains('movie.mkv'));
      await app.toggleFavorite(item);
      expect(app.isFavorite(item.key), isFalse);
    });

    test('db: 条目收藏走 user_data（dbseries 壳键直接翻壳行）', () async {
      final db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
      late int entryId;
      try {
        final media = MediaRepository(db);
        entryId = media.insertEntry(
            const EntryRow(kind: 'series', title: '直接种的库条目'));
      } finally {
        db.close();
      }
      final it = QueueItem(
        key: 'dbseries:$entryId',
        title: '直接种的库条目',
        target: const StreamTarget(),
      );
      await app.toggleFavorite(it);
      expect(app.isFavorite('dbseries:$entryId'), isTrue);
      // 壳行（series 无自有版本）在收藏页以壳卡呈现。
      final favs = app.favoriteItems();
      expect(favs.map((i) => i.title), contains('直接种的库条目'));
      expect(favs.first.key, 'dbseries:$entryId');
    });
  });

  group('生词本 dictionary_cache 化', () {
    test('add/remove/重开列表按时间倒序；与裸词查询键互不覆盖', () async {
      final vocab = VocabStore(app.learningCache);
      vocab.load();
      await vocab.add(VocabEntry(
        word: 'Switch',
        translation: 'n. 开关',
        context: 'ctx',
        mediaTitle: 'M',
        addedAt: DateTime.parse('2026-10-05T10:00:00Z'),
      ));
      // 裸词键的查词缓存（DictionaryService 形态）。
      app.learningCache.putDictionaryEntry(
        cacheKey: 'switch',
        entryJson: '{"translation":"查询结果"}',
        fetchedAtMs: 1,
      );
      expect(vocab.contains('switch'), isTrue);
      // 生词条目不被查询覆盖。
      final vocab2 = VocabStore(app.learningCache);
      vocab2.load();
      expect(vocab2.entries, hasLength(1));
      expect(vocab2.entries.first.translation, 'n. 开关');
      expect(vocab2.entries.first.context, 'ctx');
      // 删除只删生词键，不动查询缓存。
      await vocab2.remove('switch');
      expect(vocab2.entries, isEmpty);
      expect(app.learningCache.dictionaryEntry('switch'), isNotNull);
      final listing = app.learningCache.recentDictionaryEntries();
      expect(listing.map((e) => e.$1), isNot(contains('word:switch')));
    });
  });
}
