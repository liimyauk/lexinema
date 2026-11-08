import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:lexinema/db/database.dart';
import 'package:lexinema/db/media_repository.dart';
import 'package:lexinema/db/sources_repository.dart';
import 'package:lexinema/models/queue_item.dart';
import 'package:lexinema/scraper/poster_store.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/state/app_state.dart';
import 'package:lexinema/ui/videos_screen.dart';

/// 视频页的 DB 化数据源与播放卡片行为（P7：历史/收藏全部进关系表，
/// JSON 列表退役）：
/// 「全部」「最近添加」= 库条目（added_at 倒序）；服务器播放路径
/// `playNow` 即落 `media_entries`（占位目标，点卡片时重建直链）；
/// 剧集壳 → `playbackQueueFor` 展开整剧集列表；
/// `recordLocalPosition` → 「继续观看」续播。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late AppState app;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lexinema_videos_db_test');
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

  /// 直接种库数据（不跑网络管线）：一部电影 + 一部剧两集。
  Future<(int, int)> seedLibrary() async {
    final db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
    final media = MediaRepository(db);
    final sourceId = SourcesRepository(db).insert(
        const SourceRow(type: 'local', name: '本地', localPath: '/media'));
    final movie = media.insertEntry(
        const EntryRow(kind: 'movie', tmdbId: '27205', title: '盗梦空间', year: 2010));
    media.upsertVersion(VersionRow(
        entryId: movie, sourceId: sourceId, remoteKey: '/media/a.mkv'));
    final series = media.insertEntry(
        const EntryRow(kind: 'series', tmdbId: 'tv.9', title: 'Test Show'));
    final season = media.insertEntry(EntryRow(
        kind: 'season', title: 'Season 1', parentEntryId: series, indexNumber: 1));
    final episodeIds = <int>[];
    for (var ep = 1; ep <= 2; ep++) {
      final episode = media.insertEntry(EntryRow(
          kind: 'episode',
          title: '第$ep集',
          parentEntryId: season,
          indexNumber: ep));
      episodeIds.add(episode);
      media.upsertVersion(VersionRow(
          entryId: episode,
          sourceId: sourceId,
          remoteKey: '/media/show/s01e0$ep.mkv'));
    }
    db.close();
    app.notifyListeners();
    return (series, episodeIds.first);
  }

  Future<void> pumpScreen(WidgetTester tester) async {
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: app,
      child: const MaterialApp(home: Scaffold(body: VideosScreen())),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('「全部」与「最近添加」：库条目 + 服务器播放落库的条目',
      (tester) async {
    await seedLibrary();
    // 服务器播放路径：playNow 即落 media_entries（P7 历史 DB 化）。
    // addSource 走真实 keychain（security 子进程），testWidgets 的
    // fake-async 里必须经 runAsync 等真实 I/O。
    await tester.runAsync(() => app.addSource(SourceConfig(
          id: 'emby-0',
          kind: SourceKind.emby,
          name: 'Emby',
          address: 'http://10.0.0.6:8095',
        )));
    app.playNow([
      QueueItem(
        key: 'emby-0:6505',
        title: '阿凡达：火与烬',
        target: const StreamTarget(
            url: 'http://127.0.0.1:43173/lexinema_mpv_cache/abc?source=x'),
        sourceId: 'emby-0',
        remoteItemId: '6505',
      )
    ]);
    await pumpScreen(tester);

    expect(find.text('盗梦空间'), findsOneWidget);
    expect(find.text('Test Show'), findsOneWidget);
    // 集不单独占卡（剧集是一张壳卡）；服务器条目与库条目同列「全部」。
    expect(find.text('第1集'), findsNothing);
    expect(find.text('阿凡达：火与烬'), findsOneWidget);

    // 切「最近添加」：同样是库数据（服务器条目也在）。
    await tester.tap(find.text('最近添加'));
    await tester.pumpAndSettle();
    expect(find.text('盗梦空间'), findsOneWidget);
    expect(find.text('Test Show'), findsOneWidget);
    expect(find.text('阿凡达：火与烬'), findsOneWidget);
  });

  test('playbackQueueFor：剧集壳展开整剧集列表（第一集带续播进度）', () async {
    final (_, ep1) = await seedLibrary();
    final db = LexinemaDatabase.open('${dir.path}/lexinema.sqlite');
    MediaRepository(db).recordPosition(ep1, 42000);
    db.close();

    final shell = app.libraryItems().firstWhere((i) => i.title == 'Test Show');
    expect(shell.key, startsWith('dbseries:'));
    final queue = await app.playbackQueueFor(shell);
    expect(queue, hasLength(2));
    expect(queue.first.title, '第1集');
    expect(queue.first.startPosition, const Duration(milliseconds: 42000));
    expect(queue.first.target.localPath, '/media/show/s01e01.mkv');
    expect(queue.last.title, '第2集');
    expect(queue.last.startPosition, isNull);
  });

  test('prepareForReplay：db 条目按版本行重建本地路径（不走失效缓存 URL）',
      () async {
    await seedLibrary();
    final movieCard =
        app.libraryItems().firstWhere((i) => i.title == '盗梦空间');
    final stale = QueueItem(
      key: movieCard.key,
      title: '盗梦空间',
      target: const StreamTarget(
          url: 'http://127.0.0.1:1/lexinema_mpv_cache/abc?x=1'),
    );
    final rebuilt = await app.prepareForReplay(stale);
    expect(rebuilt.target.localPath, '/media/a.mkv');
    expect(rebuilt.url ?? '', isNot(contains('lexinema_mpv_cache')));
  });

  test('recordLocalPosition → 「继续观看」带续播起点', () async {
    await seedLibrary();
    final movieCard =
        app.libraryItems().firstWhere((i) => i.title == '盗梦空间');
    expect(movieCard.startPosition, isNull);

    app.recordLocalPosition(
        movieCard.key, const Duration(seconds: 90), finished: false);
    final watching = app.libraryItems(watching: true);
    expect(watching, hasLength(1));
    expect(watching.first.key, movieCard.key);
    expect(watching.first.startPosition, const Duration(seconds: 90));

    // 看完 → 移出「继续观看」。
    app.recordLocalPosition(movieCard.key, Duration.zero, finished: true);
    expect(app.libraryItems(watching: true), isEmpty);
  });

  test('posterStore 落盘后海报可解析（poster_ref → 本地路径）', () async {
    final posters = PosterStore(dir,
        client: MockClient((request) async {
          expect(request.url.host, 'image.tmdb.org');
          return http.Response.bytes([1, 2, 3, 4], 200);
        }));
    final ref = await posters.save('https://image.tmdb.org/t/p/w500/abc.jpg');
    expect(ref, startsWith('metadata/posters/'));
    final file = posters.resolve(ref);
    expect(file, isNotNull);
    expect(file!.readAsBytesSync(), [1, 2, 3, 4]);
    // 同 URL 二次保存复用同一文件名。
    expect(await posters.save('https://image.tmdb.org/t/p/w500/abc.jpg'), ref);
  });
}

extension _QueueItemUrl on QueueItem {
  String? get url => target.url;
}
