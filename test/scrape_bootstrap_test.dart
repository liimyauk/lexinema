import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/db/scrape_queue_repository.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/media_repository.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/state/app_state.dart';

/// P6-刮削启动链路：`app.json` 旧 `library` 列表 → `scrape_queue`（D2 收口）、
/// `tmdbKey` → `tmdb.apiKey`（defaults）并重建管线、启动即把队列跑完
/// （原版 `scrapeStartupProvider`）。
/// P7 起 `app.json` 迁完即删除（JSON 文档存储退役），源配置进 `sources` 表。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lexinema_scrape_boot_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('bootstrap：tmdbKey 迁 defaults + library 迁队列 + 启动刮完（兜底）',
      () async {
    File seedMediaFile() => File('${dir.path}/Inception.2010.1080p.BluRay.x264-AMIABLE.mkv')
      ..writeAsBytesSync(List.filled(16, 0));

    // 种旧状态：一个本地文件 + JSON library 条目 + 旧 tmdbKey。
    final media = seedMediaFile();
    final json = File('${dir.path}/app.json');
    json.writeAsStringSync(jsonEncode({
      'tmdbKey': 'test-key',
      'sources': [
        {
          'id': 'local-0',
          'kind': 'local',
          'name': 'Movies',
          'address': media.parent.path,
        }
      ],
      'library': [
        {
          'key': 'local:${media.path}',
          'title': 'stem',
          'localPath': media.path,
          'posterUrl': null,
        }
      ],
    }));

    final app = AppState(supportDirOverride: dir);
    await app.bootstrap();

    // tmdb key：进 defaults（内存后端），管线按有 key 重建；
    // P7：app.json 迁完整体删除，源配置进 sources 表。
    expect(app.settings.tmdbApiKey, 'test-key');
    expect(app.scraperPipeline.scraper, isNotNull);
    expect(json.existsSync(), isFalse,
        reason: 'P7：迁移完成后删除 app.json');
    expect(app.sourceConfigs, hasLength(1));
    expect(app.sourceConfigs.first.kind, SourceKind.local);
    expect(app.sourceConfigs.first.address, media.parent.path);

    // 启动刮削（unawaited）：轮询等队列跑完（TMDB 不可达 → 兜底条目）。
    final db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
    try {
      final repo = ScrapeQueueRepository(db);
      for (var i = 0; i < 100; i++) {
        if (repo.count() > 0 && repo.statusCounts().keys.toSet() == {
          ScrapeQueueRepository.done
        }) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(repo.statusCounts(), {ScrapeQueueRepository.done: 1});
      final rows = MediaRepository(db).libraryRows();
      expect(rows, hasLength(1));
      expect(rows.first.title, 'Inception');
      expect(rows.first.year, 2010);
      expect(rows.first.remoteKey, media.path);
    } finally {
      db.close();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));
}
